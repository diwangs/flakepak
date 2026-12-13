import argparse
import configparser
import fcntl
import gzip
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zlib
from pathlib import Path
from urllib.request import Request, urlopen

from extra_data import SOURCES, commit_sources, valid_sources

APP_ID = r"[A-Za-z_][A-Za-z0-9_-]*(?:\.[A-Za-z_][A-Za-z0-9_-]*){2,}"
CHECKSUM = r"[0-9a-f]{64}"
ARCH = os.environ.get("FLAKEPAK_ARCH", "x86_64")
REF = rf"(?:app|runtime)/{APP_ID}/{re.escape(ARCH)}/[A-Za-z0-9_][A-Za-z0-9_.-]*"
HASH = r"sha256-[A-Za-z0-9+/]{43}="
ASSETS = Path(os.environ.get("FLAKEPAK_ASSETS", Path(__file__).resolve().parent))


class UpdateError(Exception):
    pass


def run(*args, env=None, cwd=None, binary=False, check=True):
    result = subprocess.run(args, capture_output=True, env=env, cwd=cwd, text=not binary)
    if result.returncode and check:
        stderr = result.stderr.decode(errors="replace") if binary else result.stderr
        raise UpdateError(f"{args[0]} {args[1]}: {stderr.strip()}")
    return result


def revision_name(ref, commit, version):
    kind, ref_id, _, branch = ref.split("/")
    label = branch if kind == "runtime" else version
    if kind in {"app", "runtime"}:
        if label and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.+_-]*", label):
            name = f"{ref_id}-{label}.ostree"
            if len(name) <= 211:
                return name
        name = f"{ref_id}-{commit}.ostree"
        if len(name) <= 211:
            return name
    return "flakepak-revision"


def metadata_of(text):
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.read_string(text)
    return parser


def read_json(data):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise UpdateError(f"Duplicate JSON key {key!r}")
            result[key] = value
        return result

    return json.loads(data, object_pairs_hook=unique)


def normalize(values, source_root):
    requests = {}
    for value in values:
        request = {"appId": value} if isinstance(value, str) else value
        app_id = request["appId"]
        if not re.fullmatch(APP_ID, app_id):
            raise UpdateError(f"Invalid Flatpak application ID {app_id!r}")
        if app_id in requests:
            raise UpdateError(f"Duplicate Flatpak application {app_id}")
        if request.get("branch", "stable") != "stable":
            raise UpdateError(f"{app_id}: only the stable application branch is supported")
        pin = request.get("pin", {})
        commit = pin.get("commit")
        version = pin.get("version")
        if commit is not None and not re.fullmatch(CHECKSUM, commit):
            raise UpdateError(f"{app_id}: pin.commit must be a 64-character hexadecimal checksum")
        if version is not None and (not isinstance(version, str) or not version):
            raise UpdateError(f"{app_id}: pin.version must be a nonempty exact version")
        source = request.get("source", {})
        provider = source.get("provider", "flathub")
        fallback = source.get("fallback")
        if provider not in {"flathub", "manifest"}:
            raise UpdateError(f"{app_id}: invalid provider {provider!r}")
        if provider == "flathub" and (source.get("src") is not None or source.get("manifest") is not None):
            raise UpdateError(f"{app_id}: use source.fallback to declare a Flathub recipe")
        if provider == "manifest" and fallback is not None:
            raise UpdateError(f"{app_id}: a primary manifest cannot specify a fallback")
        extensions = request.get("extensions", [])
        if (not isinstance(extensions, list)
                or any(not isinstance(e, str) or not re.fullmatch(APP_ID, e) for e in extensions)
                or len(set(extensions)) != len(extensions)):
            raise UpdateError(f"{app_id}: extensions must be a list of distinct Flatpak extension IDs")
        snapshot = {
            "branch": "stable",
            "pin": {"commit": commit, "version": version},
            "provider": provider,
        }
        if extensions:
            snapshot["extensions"] = sorted(extensions)
        recipe = source if provider == "manifest" else fallback
        if recipe is not None:
            manifest = recipe.get("manifest")
            if not recipe.get("src") or not manifest or any(
                part in {"", ".", ".."} for part in manifest.split("/")
            ):
                raise UpdateError(f"{app_id}: supply a source root and a manifest path relative to it")
            root = (source_root / recipe["src"]).resolve(strict=True)
            run(sys.executable, str(ASSETS / "manifest_policy.py"), str(root), manifest, app_id)
            snapshot["manifest" if provider == "manifest" else "fallbackManifest"] = manifest
            recipe = {"src": str(root), "manifest": manifest,
                      "treeHash": run("nix", "hash", "path", str(root)).stdout.strip()}
        requests[app_id] = (snapshot, recipe)
    return requests


def extension_point(extension_id, declarations):
    """Find the point that an opt-in extension fills.

    `declarations` lists (ref, metadata text) for the app and its runtime.
    Returns the declaring ref and the branches to try, in Flatpak's order.
    An exact point wins over a `subdirectories` point whose ID is a prefix.
    """
    candidates = []
    for ref, text in declarations:
        metadata = metadata_of(text)
        for section in metadata.sections():
            if not section.startswith("Extension "):
                continue
            point = section.removeprefix("Extension ")
            values = metadata[section]
            if extension_id == point:
                rank = 0
            elif extension_id.startswith(point + ".") and values.getboolean("subdirectories", False):
                rank = 1
            else:
                continue
            listed = values.get("versions") or values.get("version")
            branches = ([branch.strip() for branch in listed.split(";") if branch.strip()]
                        if listed else [ref.split("/")[3]])
            candidates.append((rank, ref, branches))
    if not candidates:
        declaring = ", ".join(ref for ref, _ in declarations)
        raise UpdateError(f"{extension_id}: no extension point for it in {declaring}")
    _, ref, branches = min(candidates, key=lambda candidate: candidate[0])
    return ref, branches


def closure(app):
    return {app["primary"], app["runtime"], *app["related"]}


def validate(lock, remote):
    if lock.get("schemaVersion") != 1 or lock.get("remote") != remote:
        raise UpdateError("Lock schema or remote differs from this Flakepak version")
    revisions = lock["revisions"]
    def valid_revision(ref, revision, providers):
        project_license = revision.get("metadata", {}).get("projectLicense")
        return (
            re.fullmatch(REF, ref)
            and re.fullmatch(CHECKSUM, revision["commit"])
            and re.fullmatch(CHECKSUM, revision["contentChecksum"])
            and re.fullmatch(HASH, revision["narHash"])
            and revision["provider"] in providers
            and valid_sources(revision.get("extraData", []))
            and (not revision.get("extraData") or revision["provider"] == "flathub")
            and (project_license is None or isinstance(project_license, str) and bool(project_license.strip()))
        )

    for ref, revision in revisions.items():
        if not valid_revision(ref, revision, {"flathub", "manifest"}):
            raise UpdateError(f"{ref}: invalid locked revision")
    required = set()
    for app_id, app in lock["applications"].items():
        refs = closure(app)
        if (
            not re.fullmatch(APP_ID, app_id)
            or app["primary"] != f"app/{app_id}/{ARCH}/stable"
            or len(refs) != 2 + len(app["related"])
            or any(not ref.startswith("runtime/") for ref in {app["runtime"], *app["related"]})
            or not refs <= revisions.keys()
        ):
            raise UpdateError(f"{app_id}: invalid locked closure")
        request = app["request"]
        pin = request["pin"]
        primary = revisions[app["primary"]]
        locked_provider = primary["provider"]
        provenance = app.get("provenance", {})
        pin_commit = (provenance.get("originalCommit") if request["provider"] == "flathub"
                      and locked_provider == "manifest" else primary["commit"])
        if (
            request["provider"] not in {"manifest", "flathub"}
            or request["branch"] != "stable"
            or (locked_provider != request["provider"] and not
                (locked_provider == "manifest" and re.fullmatch(CHECKSUM, pin_commit or "")))
            or (pin["commit"] is not None and pin["commit"] != pin_commit)
            or (pin["version"] is not None and pin["version"] != primary.get("metadata", {}).get("version"))
        ):
            raise UpdateError(f"{app_id}: locked revision disagrees with its request")
        for extension_id in request.get("extensions", []):
            if not any(ref.startswith(f"runtime/{extension_id}/") for ref in app["related"]):
                raise UpdateError(f"{app_id}: requested extension {extension_id} is missing from the lock")
        output_refs = {ref for ref in refs if revisions[ref]["provider"] == "manifest"}
        if output_refs:
            recipe = app["recipe"]
            if (
                locked_provider != "manifest"
                or set(recipe["outputs"]) != output_refs
                or (recipe["manifest"] != request.get("manifest", request.get("fallbackManifest"))
                    and not (recipe.get("sourceKind") == "flathub-github"
                             and re.fullmatch("[0-9a-f]{40}", recipe.get("revision", ""))))
                or not isinstance(recipe.get("fetchSubmodules", False), bool)
                or not re.fullmatch(HASH, recipe["treeHash"])
                or not re.fullmatch(HASH, recipe["sourceCacheHash"])
                or any(revisions[ref].get("recipe") != app_id for ref in output_refs)
                or not all(valid_revision(ref, revision, {"flathub"}) and not revision.get("extraData")
                           for ref, revision in recipe["buildRevisions"].items())
            ):
                raise UpdateError(f"{app_id}: invalid locked manifest recipe")
        required.update(refs)
    if required != revisions.keys():
        raise UpdateError("Lock contains revisions outside the application closure")


class Resolver:
    def __init__(self, directory, remote, old):
        from gi import require_version

        require_version("Flatpak", "1.0")
        require_version("OSTree", "1.0")
        from gi.repository import Flatpak, Gio, GLib, OSTree

        self.flatpak, self.glib, self.ostree = Flatpak, GLib, OSTree
        self.directory = directory
        self.remote = remote
        self.old_revisions = old["revisions"]
        self.old_apps = old["applications"]
        self.fetched = {}
        self.repo = directory / "install" / "repo"
        self.env = {
            **os.environ,
            "HOME": str(directory / "home"),
            "FLATPAK_USER_DIR": str(self.repo.parent),
            "FLATPAK_SYSTEM_DIR": str(directory / "system"),
            "FLATPAK_GL_DRIVERS": "default",
            "GSETTINGS_BACKEND": "memory",
            "XDG_DATA_HOME": str(directory / "data"),
            "XDG_CACHE_HOME": str(directory / "cache"),
            "XDG_CONFIG_HOME": str(directory / "config"),
        }
        # Libflatpak looks up graphics-driver policy in the process environment.
        os.environ["FLATPAK_GL_DRIVERS"] = "default"
        os.environ["GSETTINGS_BACKEND"] = "memory"
        Path(self.env["HOME"]).mkdir()
        run(
            "flatpak", "remote-add", "--user", "--gpg-import=" + str(ASSETS / "flathub.gpg"),
            remote["name"], remote["url"], env=self.env,
        )
        self.ost("config", "set", "core.min-free-space-percent", "0")
        self.ost("config", "set", f'remote "{remote["name"]}".gpg-verify-summary', "true")
        self.ost("config", "set", f'remote "{remote["name"]}".tls-ca-path', os.environ["FLAKEPAK_CA"])
        self.ost("remote", "summary", "--list-metadata-keys", remote["name"])
        run("flatpak", "config", "--user", "--set", "languages", "en", env=self.env)
        self.installation = Flatpak.Installation.new_for_path(Gio.File.new_for_path(str(self.repo.parent)), True, None)
        self.ostree_repo = OSTree.Repo.new(Gio.File.new_for_path(str(self.repo)))
        self.ostree_repo.open(None)

    def ost(self, *args, **kwargs):
        return run("ostree", "--repo=" + str(self.repo), *args, env=self.env, **kwargs)

    def transaction(self, ref):
        transaction = self.flatpak.Transaction.new_for_installation(self.installation, None)
        transaction.set_default_arch(ARCH)
        transaction.set_no_interaction(True)
        transaction.set_disable_auto_pin(True)
        transaction.add_install(self.remote["name"], ref, None)
        steps = {}

        def resolved(current):
            for op in current.get_operations():
                steps[op.get_ref()] = (op.get_commit(), op.get_remote())
            return False

        transaction.connect("ready", resolved)
        try:
            transaction.run(None)
        except self.glib.Error:
            if not steps:
                raise
        if ref not in steps:
            raise UpdateError(f"{ref}: Flatpak transaction returned no installation candidate")
        if any(remote != self.remote["name"] for _, remote in steps.values()):
            raise UpdateError(f"{ref}: dependency resolution returned a different remote")
        return {name: commit for name, (commit, _) in steps.items()}

    def stage(self, ref, commit):
        key = (ref, commit)
        if key not in self.fetched:
            target = Path(tempfile.mkdtemp(dir=self.directory)) / "flakepak-revision"
            print(f"Verifying {ref}@{commit}", file=sys.stderr)
            env = {
                **self.env,
                "url": self.remote["url"],
                "remoteName": self.remote["name"],
                "collectionId": self.remote["collectionId"],
                "ref": ref,
                "commit": commit,
                "gpgKey": str(ASSETS / "flathub.gpg"),
                "caBundle": os.environ["FLAKEPAK_CA"],
                "canonicalize": str(ASSETS / "canonicalize.sh"),
                "out": str(target),
            }
            run("bash", str(ASSETS / "fetch-revision.sh"), env=env)
            self.fetched[key] = target
        return self.fetched[key]

    def signed_metadata(self, ref, commit):
        self.ost("pull", "--commit-metadata-only", "--depth=0", "--disable-static-deltas",
                 "--http-header=User-Agent=flakepak/0.1",
                 self.remote["name"], f"{ref}@{commit}")
        self.ost("show", "--gpg-verify-remote=" + self.remote["name"], commit)
        _, variant, _ = self.ostree_repo.load_commit(commit)
        fields = variant.get_child_value(0)
        metadata = fields.unpack()
        if ref not in metadata.get("ostree.ref-binding", []):
            raise UpdateError(f"{ref}@{commit}: wrong signed ref binding")
        if metadata.get("ostree.collection-binding", self.remote["collectionId"]) != self.remote["collectionId"]:
            raise UpdateError(f"{ref}@{commit}: wrong signed collection binding")
        if SOURCES in metadata:
            try:
                metadata[SOURCES] = commit_sources(fields)
            except ValueError as error:
                raise UpdateError(f"{ref}@{commit}: {error}") from error
        return metadata, self.ostree.commit_get_parent(variant), variant.get_child_value(3).get_string()

    def app_metadata(self, ref, commit, repo=None):
        old = self.old_revisions.get(ref)
        cached = None
        if repo is None and old and old["provider"] == "flathub" and old["commit"] == commit:
            cached = old.get("metadata", {})
            if "projectLicense" in cached:
                return cached
        app_id = ref.split("/")[1]
        path = repo if repo is not None else self.stage(ref, commit) / "repo"
        metadata = {"projectLicense": None}
        locations = [f"app-info/xmls/{app_id}.xml.gz"]
        locations.extend(
            f"{directory}/{component_id}.{suffix}.xml"
            for directory, suffix in (("metainfo", "metainfo"), ("appdata", "appdata"))
            for component_id in (app_id, app_id + ".desktop")
        )
        for location in locations:
            stream = run("ostree", "--repo=" + str(path), "cat", commit,
                         f"/files/share/{location}", binary=True, check=False)
            if stream.returncode:
                continue
            try:
                data = gzip.decompress(stream.stdout) if location.endswith(".gz") else stream.stdout
                root = ET.fromstring(data)
            except (ET.ParseError, LookupError, OSError, EOFError, zlib.error):
                continue
            components = [root] if root.tag == "component" else root.findall("component")
            for component in components:
                if component.findtext("id") not in {app_id, app_id + ".desktop"}:
                    continue
                release = component.find("./releases/release")
                if location == locations[0] and release is not None and release.get("version"):
                    metadata.setdefault("version", release.get("version"))
                expression = (component.findtext("project_license") or "").strip()
                if expression:
                    metadata["projectLicense"] = expression
                    break
            if metadata["projectLicense"] is not None:
                break
        if cached is not None:
            # Keep the fixed-output name of a revision that was already locked.
            return {**cached, "projectLicense": metadata["projectLicense"]}
        return metadata

    def revision(self, ref, commit, app_metadata=None, extra_data=None):
        version = (app_metadata or {}).get("version")
        old = self.old_revisions.get(ref)
        if old and old["provider"] == "flathub" and old["commit"] == commit and (
            version is None or old.get("metadata", {}).get("version") == version
        ):
            record = {**old}
        else:
            target = self.stage(ref, commit)
            record = self.record(target, "flathub", version)
        if app_metadata is not None:
            record["metadata"] = app_metadata
        if extra_data:
            record["extraData"] = extra_data
        else:
            record.pop("extraData", None)
        return record

    def record(self, target, provider, version=None):
        # Reading AppStream metadata can populate the writable OSTree cache.
        # Reset the scratch directory so the hash matches the Nix rebuild.
        repo_tmp = target / "repo" / "tmp"
        shutil.rmtree(repo_tmp)
        repo_tmp.mkdir()
        record = json.loads((target / "revision.json").read_text())
        name = revision_name(record.pop("ref"), record["commit"], version)
        record["narHash"] = run("nix", "hash", "path", str(target)).stdout.strip()
        record["provider"] = provider
        if version is not None:
            record["metadata"] = {"version": version}
        run("nix", "store", "add", "--mode", "nar", "--name", name, str(target))
        return record

    def add_extensions(self, app, revisions, declarations, extensions):
        for extension_id in extensions:
            point_ref, branches = extension_point(extension_id, declarations)
            for branch in branches:
                ref = f"runtime/{extension_id}/{ARCH}/{branch}"
                if not re.fullmatch(REF, ref):
                    raise UpdateError(f"{extension_id}: invalid extension ref {ref}")
                try:
                    steps = self.transaction(ref)
                except (UpdateError, self.glib.Error):
                    continue
                break
            else:
                raise UpdateError(f"{extension_id}: not published for {point_ref} "
                                  f"on branch {' or '.join(branches)}")
            for dependency, commit in steps.items():
                if dependency in revisions:
                    if revisions[dependency]["commit"] != commit:
                        raise UpdateError(f"{extension_id}: {dependency} changed during resolution")
                    continue
                entry, _, _ = self.signed_metadata(dependency, commit)
                revisions[dependency] = self.revision(dependency, commit, None, entry.get(SOURCES))
            app["related"] = sorted(set(app["related"]) | (steps.keys() - {app["primary"], app["runtime"]}))

    def resolve(self, app_id, request, recipe):
        ref = f"app/{app_id}/{ARCH}/{request['branch']}"
        steps = self.transaction(ref)
        latest = steps[ref]
        latest_metadata, latest_parent, latest_subject = self.signed_metadata(ref, latest)
        chosen = request["pin"]["commit"] or latest
        target_version = request["pin"]["version"]
        metadata, parent, subject = (latest_metadata, latest_parent, latest_subject)
        if chosen != latest:
            metadata, parent, subject = self.signed_metadata(ref, chosen)
        app_metadata = self.app_metadata(ref, chosen)
        version = app_metadata.get("version")
        for _ in range(30):
            if not target_version or version == target_version or not parent or request["pin"]["commit"]:
                break
            chosen = parent
            metadata, parent, subject = self.signed_metadata(ref, chosen)
            app_metadata = self.app_metadata(ref, chosen)
            version = app_metadata.get("version")
        if target_version and version != target_version:
            raise UpdateError(f"{ref}@{chosen}: requested version {target_version!r}, found {version!r}")
        if metadata.get("xa.metadata") != latest_metadata.get("xa.metadata"):
            raise UpdateError(f"{ref}@{chosen}: historical dependency metadata differs; an existing exact lock is required")
        runtime = "runtime/" + metadata_of(metadata["xa.metadata"])["Application"]["runtime"]
        if runtime not in steps or not re.fullmatch(REF, runtime):
            raise UpdateError(f"{ref}@{chosen}: required runtime {runtime} is absent from the Flathub transaction")
        steps[ref] = chosen
        app = {
            "request": request,
            "primary": ref,
            "runtime": runtime,
            "related": sorted(steps.keys() - {ref, runtime}),
        }
        if recipe:
            app["fallback"] = {key: recipe[key] for key in ("manifest", "treeHash")}
        elif not metadata.get(SOURCES):
            previous = self.old_revisions.get(ref)
            evidence = self.old_apps.get(app_id, {}).get("fallback", {})
            discovered = None
            if (previous and previous["commit"] == chosen and
                    evidence.get("confidence") == "subject-and-app-id"):
                discovered = evidence
            else:
                discovered = self.discover_recipe(app_id, subject)
            if discovered:
                app["fallback"] = discovered
        revisions = {}
        signed = {}
        for dependency, commit in steps.items():
            if dependency == ref:
                entry = metadata
            else:
                entry, _, _ = self.signed_metadata(dependency, commit)
            signed[dependency] = entry
            revisions[dependency] = self.revision(
                dependency, commit, app_metadata if dependency == ref else None, entry.get(SOURCES)
            )
        if request.get("extensions"):
            declarations = [(ref, metadata["xa.metadata"]), (runtime, signed[runtime]["xa.metadata"])]
            self.add_extensions(app, revisions, declarations, request["extensions"])
        return app, revisions

    def github_tree(self, app_id, revision, *, fetch_submodules=False, tree_hash=None):
        if fetch_submodules:
            recipe = {"revision": revision, "fetchSubmodules": True}
            if tree_hash is None:
                tree_hash = self.probe_manifest_hash(app_id, recipe, "recipe-tree")
            recipe["treeHash"] = tree_hash
            result = self.manifest_build(app_id, recipe, "recipe-tree")
            return Path(result.stdout.strip()), tree_hash

        source = f"github:flathub/{app_id}/{revision}"
        result = json.loads(run("nix", "flake", "prefetch", "--json", source).stdout)
        return Path(result["storePath"]), result["hash"]

    def discover_recipe(self, app_id, subject):
        candidate = re.search(r"\(([0-9a-f]{7,40})\)$|\b([0-9a-f]{40})\b", subject)
        if not candidate:
            return None
        short = candidate.group(1) or candidate.group(2)
        fallback = {"repository": f"https://github.com/flathub/{app_id}.git",
                    "candidateRevision": short, "evidence": "ostree-commit-subject",
                    "confidence": "unverified"}
        try:
            request = Request(f"https://api.github.com/repos/flathub/{app_id}/commits/{short}",
                              headers={"User-Agent": "flakepak/0.1"})
            with urlopen(request, timeout=15) as response:
                revision = json.load(response)["sha"]
            if not re.fullmatch("[0-9a-f]{40}", revision) or not revision.startswith(short):
                raise UpdateError("GitHub returned a different commit")
            root, tree_hash = self.github_tree(app_id, revision)
            if (root / ".gitmodules").is_file():
                root, tree_hash = self.github_tree(app_id, revision, fetch_submodules=True)
                fallback["fetchSubmodules"] = True
            for suffix in (".yml", ".yaml", ".json"):
                manifest = app_id + suffix
                if (root / manifest).is_file():
                    run(sys.executable, str(ASSETS / "manifest_policy.py"), str(root), manifest, app_id)
                    return {**fallback, "revision": revision, "manifest": manifest,
                            "treeHash": tree_hash, "confidence": "subject-and-app-id"}
            raise UpdateError("no top-level manifest matching the application ID")
        except (UpdateError, OSError, ValueError, KeyError, TypeError) as error:
            print(f"{app_id}: could not validate manifest provenance ({error})", file=sys.stderr)
            return fallback

    def manifest_build(self, app_id, recipe, stage, check=True):
        control = self.directory / "manifest-build.json"
        control.write_text(json.dumps({"appId": app_id, "recipe": recipe,
                                       "remote": self.remote, "stage": stage}))
        return run("nix", "build", "--no-link", "--print-out-paths",
                   "--file", os.environ["FLAKEPAK_MANIFEST_EXPRESSION"],
                   "--argstr", "dataFile", str(control), check=check)

    def probe_manifest_hash(self, app_id, recipe, stage):
        probe = self.manifest_build(app_id, recipe, stage, check=False)
        if probe.returncode:
            # A fixed-output build with a placeholder hash reports the observed NAR hash.
            hashes = set(re.findall(r"got:\s+(sha256-[A-Za-z0-9+/]{43}=)", probe.stderr))
            if len(hashes) != 1:
                raise UpdateError(f"{app_id}: {stage} build failed: {probe.stderr.strip()}")
            return hashes.pop()
        return run("nix", "hash", "path", probe.stdout.strip()).stdout.strip()

    def locked_github_tree(self, app_id, recipe):
        if recipe.get("fetchSubmodules", False):
            return self.github_tree(app_id, recipe["revision"], fetch_submodules=True,
                                    tree_hash=recipe["treeHash"])[0]
        root, tree_hash = self.github_tree(app_id, recipe["revision"])
        if tree_hash != recipe["treeHash"]:
            raise UpdateError(f"{app_id}: historical manifest tree hash changed")
        return root

    def add_build_dependency(self, app_id, steps, build_revisions):
        for dep, commit in steps.items():
            if dep in build_revisions:
                if build_revisions[dep]["commit"] != commit:
                    raise UpdateError(f"{app_id}: build dependency {dep} changed during resolution")
                continue
            metadata, _, _ = self.signed_metadata(dep, commit)
            if metadata.get(SOURCES):
                raise UpdateError(f"{dep}@{commit}: extra data is unsupported for manifest build dependencies")
            build_revisions[dep] = self.revision(dep, commit)

    def sdk_extension(self, app_id, extension_id, sdk, sdk_metadata):
        """Resolve an SDK extension at the first branch the SDK's extension point lists."""
        _, branches = extension_point(extension_id, [(sdk, sdk_metadata)])
        for branch in branches:
            ref = f"runtime/{extension_id}/{ARCH}/{branch}"
            if not re.fullmatch(REF, ref):
                raise UpdateError(f"{app_id}: invalid SDK extension ref {ref}")
            try:
                return self.transaction(ref)
            except (UpdateError, self.glib.Error):
                continue
        raise UpdateError(f"{app_id}: SDK extension {extension_id} is not published for {sdk} "
                          f"on branch {' or '.join(branches)}")

    def resolve_manifest(self, app_id, request, recipe, previous, old):
        app_ref = f"app/{app_id}/{ARCH}/stable"
        fallback = previous.get("fallback") if previous else None
        if request["provider"] == "flathub" and not previous:
            raise UpdateError(f"{app_id}: a fallback transition requires a previous Flathub lock")
        if recipe is None:
            binary = old["revisions"][previous["primary"]] if previous else None
            if binary and binary["provider"] == "flathub":
                if binary.get("extraData"):
                    raise UpdateError(f"{app_id}: historical source-build fallback does not support Flatpak extra data")
                if not fallback or fallback.get("confidence") != "subject-and-app-id":
                    metadata, _, subject = self.signed_metadata(app_ref, binary["commit"])
                    if metadata.get(SOURCES):
                        raise UpdateError(f"{app_id}: historical source-build fallback does not support Flatpak extra data")
                    fallback = self.discover_recipe(app_id, subject)
            if (not fallback or fallback.get("confidence") != "subject-and-app-id"
                    or not {"revision", "treeHash", "manifest"} <= fallback.keys()):
                raise UpdateError(f"{app_id}: no verified historical recipe, declare source.fallback")
            source = self.locked_github_tree(app_id, fallback)
            recipe = {key: fallback[key] for key in ("manifest", "treeHash", "revision", "fetchSubmodules")
                      if key in fallback}
            recipe.update(src=str(source), sourceKind="flathub-github")
        root = Path(recipe["src"])
        manifest = json.loads(run(os.environ["FLAKEPAK_BUILDER"], "--show-manifest",
                                  str(root / recipe["manifest"]), cwd=self.directory).stdout)
        branch = manifest.get("runtime-version", "stable")
        runtime = f"runtime/{manifest['runtime']}/{ARCH}/{branch}"
        sdk = f"runtime/{manifest['sdk']}/{ARCH}/{branch}"
        build_refs = [runtime, sdk]
        if "base" in manifest:
            base_branch = manifest.get("base-version", branch)
            build_refs.append(f"app/{manifest['base']}/{ARCH}/{base_branch}")
        for ref in build_refs:
            if not re.fullmatch(REF, ref):
                raise UpdateError(f"{app_id}: invalid build dependency {ref}")
        extensions = manifest.get("sdk-extensions", [])
        if not isinstance(extensions, list) or not all(isinstance(ext, str) for ext in extensions):
            raise UpdateError(f"{app_id}: sdk-extensions must be a list of IDs")
        print(f"Prefetching sources for {app_id}", file=sys.stderr)
        source_hash = self.probe_manifest_hash(app_id, recipe, "sources")
        build_revisions = {}
        runtime_refs = set()
        for ref in dict.fromkeys(build_refs):
            steps = self.transaction(ref)
            if ref == runtime:
                runtime_refs = steps.keys()
            self.add_build_dependency(app_id, steps, build_revisions)
        if extensions:
            sdk_metadata, _, _ = self.signed_metadata(sdk, build_revisions[sdk]["commit"])
            for extension_id in extensions:
                steps = self.sdk_extension(app_id, extension_id, sdk, sdk_metadata["xa.metadata"])
                self.add_build_dependency(app_id, steps, build_revisions)
        built_recipe = {**recipe, "buildRevisions": build_revisions,
                        "sourceCacheHash": source_hash}
        print(f"Building pinned manifest for {app_id}", file=sys.stderr)
        repository = Path(self.manifest_build(app_id, built_recipe, "build").stdout.strip()) / "repo"
        outputs = sorted(ref for ref in run("ostree", "--repo=" + str(repository), "refs").stdout.splitlines()
                         if ref.startswith(("app/", "runtime/")))
        if app_ref not in outputs or any(not re.fullmatch(REF, ref) or
                                        (ref.startswith("app/") and ref != app_ref) for ref in outputs):
            raise UpdateError(f"{app_id}: unexpected manifest output refs {', '.join(outputs)}")
        app = {"request": request, "primary": app_ref, "runtime": runtime,
               "related": sorted((set(outputs) | set(runtime_refs)) - {app_ref, runtime})}
        app["recipe"] = {key: value for key, value in built_recipe.items() if key != "src"}
        app["recipe"]["outputs"] = outputs
        revisions = {ref: build_revisions[ref] for ref in runtime_refs}
        for ref in outputs:
            if ref in revisions:
                raise UpdateError(f"{app_id}: output {ref} conflicts with a binary dependency")
            commit = run("ostree", "--repo=" + str(repository), "rev-parse", ref).stdout.strip()
            app_metadata = self.app_metadata(ref, commit, repository) if ref == app_ref else None
            version = (app_metadata or {}).get("version")
            target = Path(tempfile.mkdtemp(dir=self.directory)) / "flakepak-revision"
            run("bash", str(ASSETS / "canonicalize.sh"), str(repository), ref, commit, str(target))
            revisions[ref] = {**self.record(target, "manifest", version), "recipe": app_id}
            if app_metadata is not None:
                revisions[ref]["metadata"] = app_metadata
        if request.get("extensions"):
            app_commit = run("ostree", "--repo=" + str(repository), "rev-parse", app_ref).stdout.strip()
            app_text = run("ostree", "--repo=" + str(repository), "cat", app_commit, "/metadata").stdout
            runtime_metadata, _, _ = self.signed_metadata(runtime, build_revisions[runtime]["commit"])
            self.add_extensions(app, revisions,
                                [(app_ref, app_text), (runtime, runtime_metadata["xa.metadata"])],
                                request["extensions"])
        if request["provider"] == "flathub":
            if fallback is not None:
                app["fallback"] = fallback
            primary = revisions[app_ref]
            original = previous.get("provenance")
            if original is None:
                binary = old["revisions"][previous["primary"]]
                original = {"originalCommit": binary["commit"],
                            "originalContentChecksum": binary["contentChecksum"],
                            "originalVersion": binary.get("metadata", {}).get("version")}
            original_version = original.get("originalVersion")
            rebuilt_version = primary.get("metadata", {}).get("version")
            if original_version is not None and rebuilt_version != original_version:
                raise UpdateError(f"{app_id}: rebuilt version {rebuilt_version!r}, expected {original_version!r}")
            classification = "equivalent-rebuild"
            if primary["commit"] == original["originalCommit"]:
                classification = "exact-commit"
            elif primary["contentChecksum"] == original["originalContentChecksum"]:
                classification = "content-match"
            app["provenance"] = {**original, "classification": classification}
        return app, revisions

    def retained_license(self, app_id, app, revision, recipe):
        ref = app["primary"]
        commit = revision["commit"]
        if revision["provider"] == "flathub":
            return self.app_metadata(ref, commit)["projectLicense"]

        locked = app["recipe"]
        if recipe is not None:
            source = recipe["src"]
        elif locked.get("sourceKind") == "flathub-github":
            source = self.locked_github_tree(app_id, locked)
        else:
            raise UpdateError(f"{app_id}: declare the locked fallback source")
        repository = Path(self.manifest_build(app_id, {**locked, "src": str(source)}, "build").stdout.strip()) / "repo"
        actual = run("ostree", "--repo=" + str(repository), "rev-parse", ref).stdout.strip()
        if actual != commit:
            raise UpdateError(f"{ref}: locked manifest produced {actual}, expected {commit}")
        return self.app_metadata(ref, commit, repository)["projectLicense"]


def update(old, remote, requests, targets, refresh_pinned, provider, make_resolver):
    applications = {}
    revisions = {}
    pending = []
    backfill = []
    for app_id, (request, recipe) in requests.items():
        previous = old["applications"].get(app_id)
        previous_provider = old["revisions"][previous["primary"]]["provider"] if previous else None
        use_manifest = request["provider"] == "manifest" or provider == "manifest" or (
            provider is None and previous_provider == "manifest"
        )
        if app_id in targets and provider == "flathub" and request["provider"] == "manifest":
            raise UpdateError(f"{app_id}: a primary custom manifest has no Flathub provider")
        previous_recipe = previous.get("recipe", previous.get("fallback", {})) if previous else {}
        same_recipe = recipe is None or previous_recipe.get("treeHash") == recipe["treeHash"]
        unchanged_request = previous and previous["request"] == request and same_recipe
        same_provider = previous_provider == ("manifest" if use_manifest else "flathub")
        retained_pin = (request["pin"]["commit"] is not None or
                        (request["pin"]["version"] is not None and not refresh_pinned))
        keep = unchanged_request and same_provider and (retained_pin or use_manifest)
        if app_id not in targets or keep:
            if not unchanged_request:
                raise UpdateError(f"{app_id}: missing or stale lock entry, include it in the update")
            applications[app_id] = previous
            revisions.update({ref: old["revisions"][ref] for ref in closure(previous)})
            if app_id in targets and "projectLicense" not in revisions[previous["primary"]].get("metadata", {}):
                backfill.append(app_id)
        else:
            pending.append((app_id, use_manifest))

    if pending or backfill:
        try:
            resolver = make_resolver()
        except Exception as error:
            raise UpdateError(f"Cannot initialize Flathub resolution for {remote['url']}: {error}") from error
        for app_id in sorted(backfill):
            app = applications[app_id]
            ref = app["primary"]
            revision = revisions[ref]
            try:
                license_expression = resolver.retained_license(app_id, app, revision, requests[app_id][1])
            except Exception as error:
                raise UpdateError(f"{app_id}: could not read the locked license: {error}") from error
            revisions[ref] = {
                **revision,
                "metadata": {**revision.get("metadata", {}), "projectLicense": license_expression},
            }
        for app_id, use_manifest in sorted(pending):
            print(f"Resolving {app_id} from {remote['url']}", file=sys.stderr)
            request, recipe = requests[app_id]
            try:
                if use_manifest:
                    app, resolved = resolver.resolve_manifest(app_id, request, recipe,
                                                              old["applications"].get(app_id), old)
                else:
                    app, resolved = resolver.resolve(app_id, request, recipe)
            except Exception as error:
                name = "manifest" if use_manifest else "flathub"
                raise UpdateError(f"{app_id} ({name}, {remote['url']}): {error}") from error
            for ref, revision in resolved.items():
                previous = revisions.get(ref)
                if previous:
                    identity = ("commit", "provider", "narHash")
                    if (any(previous[key] != revision[key] for key in identity)
                        or previous.get("extraData", []) != revision.get("extraData", [])):
                        raise UpdateError(f"{app_id}: shared ref {ref} requires "
                                          f"{revision['provider']} {revision['commit']}, "
                                          f"but an application retains {previous['provider']} {previous['commit']}. "
                                          "Update the dependent applications together.")
                    continue
                revisions[ref] = revision
            applications[app_id] = app

    candidate = {"schemaVersion": 1, "remote": remote, "applications": applications, "revisions": revisions}
    validate(candidate, remote)
    return candidate


def show_changes(old, candidate):
    for app_id in sorted(old["applications"].keys() | candidate["applications"].keys()):
        before = old["applications"].get(app_id)
        after = candidate["applications"].get(app_id)
        if before is None or after is None:
            print(f"{app_id}: {'added' if before is None else 'removed'}")
            continue
        for key in ("request", "runtime", "related", "fallback", "provenance"):
            if before.get(key) != after.get(key):
                print(f"{app_id}: {key} {before.get(key)} -> {after.get(key)}")
    for ref, revision in sorted(candidate["revisions"].items()):
        before = old["revisions"].get(ref)
        if before and before != revision:
            old_version = before.get("metadata", {}).get("version")
            version = revision.get("metadata", {}).get("version")
            if (before["provider"], before["commit"], old_version) != (revision["provider"], revision["commit"], version):
                print(f"{ref}: {before['provider']} {before['commit']} ({old_version}) -> "
                      f"{revision['provider']} {revision['commit']} ({version})")
        old_metadata = (before or {}).get("metadata", {})
        new_metadata = revision.get("metadata", {})
        if "projectLicense" in new_metadata and (
            "projectLicense" not in old_metadata or old_metadata["projectLicense"] != new_metadata["projectLicense"]
        ):
            print(f"{ref}: project license {old_metadata.get('projectLicense', 'unrecorded')!r} -> "
                  f"{new_metadata['projectLicense']!r}")
        sources = revision.get("extraData", [])
        if (before or {}).get("extraData", []) != sources:
            for source in sources:
                print(f"{ref}: extra data {source['name']} ({source['downloadSize']} bytes, "
                      f"sha256 {source['sha256']}) from {source['url']}")
            if not sources:
                print(f"{ref}: extra data removed")


def write_atomic(path, candidate, previous):
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        if (path.read_bytes() if path.exists() else None) != previous:
            raise UpdateError(f"{path}: lock changed during resolution, retry the update")
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
            try:
                data = json.dumps(candidate, sort_keys=True, indent=2, ensure_ascii=False) + "\n"
                os.fchmod(output.fileno(), path.stat().st_mode & 0o777 if previous is not None else 0o644)
                output.write(data.encode())
                output.flush()
                os.fsync(output.fileno())
                os.replace(output.name, path)
            finally:
                Path(output.name).unlink(missing_ok=True)
    finally:
        os.close(directory)


def selected_configuration(flake, nixos, home):
    if nixos or home:
        return ("nixosConfigurations", nixos) if nixos else ("homeConfigurations", home)
    configurations = []
    for attribute in ("nixosConfigurations", "homeConfigurations"):
        result = run("nix", "eval", "--json", f"{flake}#{attribute}",
                     "--apply", "builtins.attrNames", check=False)
        if result.returncode == 0:
            configurations.extend((attribute, name) for name in json.loads(result.stdout))
    if len(configurations) != 1:
        raise UpdateError("Select a configuration with --nixos, --home, or --requests")
    return configurations[0]


def main():
    parser = argparse.ArgumentParser(description="Resolve a selected Flatpak closure and update its lock")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--requests", type=Path, help="JSON list of package requests")
    source.add_argument("--nixos", metavar="HOST", help="nixosConfigurations attribute")
    source.add_argument("--home", metavar="PROFILE", help="homeConfigurations attribute")
    parser.add_argument("--flake", default=".", help="configuration flake (default: .)")
    parser.add_argument("--lock-file", default="flakepak.lock", type=Path, help="output lock path (default: %(default)s)")
    parser.add_argument("--provider", choices=["flathub", "manifest"], help="explicit provider transition")
    parser.add_argument("--refresh-pinned", action="store_true")
    parser.add_argument("--check", action="store_true", help="return 1 if the lock would change")
    parser.add_argument("apps", nargs="*", metavar="APP_ID")
    args = parser.parse_args()
    try:
        remote = json.loads((ASSETS / "remote.json").read_text())
        path = args.lock_file.resolve()
        previous = path.read_bytes() if path.exists() else None
        old = read_json(previous) if previous is not None else {
            "schemaVersion": 1, "remote": remote, "applications": {}, "revisions": {},
        }
        validate(old, remote)
        if args.requests:
            values = read_json(args.requests.read_text())
        else:
            prefix, name = selected_configuration(args.flake, args.nixos, args.home)
            attribute = f"{args.flake}#{prefix}.{json.dumps(name)}.config.flakepak.normalizedRequests"
            values = list(json.loads(run("nix", "eval", "--json", attribute).stdout).values())
        requests = normalize(values, args.requests.resolve().parent if args.requests else Path.cwd())
        targets = set(args.apps) if args.apps else requests.keys()
        if args.provider == "manifest" and not args.apps:
            raise UpdateError("List the application IDs to explicitly transition to the manifest provider")
        if targets - requests.keys():
            raise UpdateError("Unknown selected apps: " + ", ".join(sorted(targets - requests.keys())))
        if args.apps and old["applications"].keys() - requests.keys():
            raise UpdateError("Application set changed; run a full update to remove deselected apps")
        with tempfile.TemporaryDirectory(prefix="flakepak-") as temp:
            candidate = update(old, remote, requests, targets, args.refresh_pinned, args.provider,
                               lambda: Resolver(Path(temp), remote, old))
        if previous is not None and candidate == old:
            print(f"{path}: up to date")
            return 0
        show_changes(old, candidate)
        if args.check:
            print(f"{path}: would change")
            return 1
        write_atomic(path, candidate, previous)
        print(f"Updated {path}")
        return 0
    except (UpdateError, OSError, ValueError, KeyError, TypeError) as error:
        print(f"Flakepak: {error}\nThe Flatpak lock was left unchanged.", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
