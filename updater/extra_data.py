"""Decode Flatpak extra data and supply it to a local install transaction."""

import configparser
import json
import re
import shutil
import sys
from graphlib import TopologicalSorter
from pathlib import Path


SOURCES = "xa.extra-data-sources"
DETACHED_DATA = "xa.extra-data"
SOURCE_FIELDS = {"name", "url", "sha256", "downloadSize", "installedSize"}


def valid_sources(sources):
    if not isinstance(sources, list):
        return False
    names = set()
    for source in sources:
        if not isinstance(source, dict) or set(source) != SOURCE_FIELDS:
            return False
        name, url, digest = (source[key] for key in ("name", "url", "sha256"))
        if (
            not isinstance(name, str)
            or not re.fullmatch(r"[A-Za-z0-9._+-]+", name)
            or name in {".", ".."} or name in names
            or not isinstance(url, str)
            or not re.fullmatch(r"https://[A-Za-z0-9.-]+(?::[0-9]+)?(?:[/?][!-~]*)?", url)
            or "#" in url or "\\" in url
            or not isinstance(digest, str)
            or not re.fullmatch(r"[0-9a-f]{64}", digest)
            or type(source["downloadSize"]) is not int
            or not 0 < source["downloadSize"] < 2**63
            or type(source["installedSize"]) is not int
            or not 0 <= source["installedSize"] < 2**63
        ):
            return False
        names.add(name)
    return True


def commit_sources(metadata):
    variant = metadata.lookup_value(SOURCES, None)
    if variant is None:
        return []
    if variant.get_type_string() != "a(ayttays)":
        raise ValueError("invalid Flatpak extra-data metadata type")

    def size(value):
        # Flatpak stores the sizes in big-endian order inside the GVariant.
        return int.from_bytes(value.to_bytes(8, sys.byteorder), "big")

    sources = []
    for name, download, installed, digest, url in variant.unpack():
        name = bytes(name)
        if not name.endswith(b"\0"):
            raise ValueError("invalid Flatpak extra-data filename")
        sources.append({
            "name": name[:-1].decode("ascii"),
            "url": url,
            "sha256": bytes(digest).hex(),
            "downloadSize": size(download),
            "installedSize": size(installed),
        })
    if not valid_sources(sources):
        raise ValueError("invalid or unsupported Flatpak extra-data source")
    return sources


def install_order(revisions, repo, installation):
    runtimes = TopologicalSorter()
    apps = []
    cache = installation / "extra-data"
    for ref, revision in sorted(revisions.items()):
        _, commit = repo.resolve_rev(ref, False)
        _, obj, _ = repo.load_commit(commit)
        metadata = obj.get_child_value(0)
        expected = revision.get("extraData", [])
        try:
            sources = commit_sources(metadata)
        except ValueError as error:
            raise ValueError(f"{ref}@{commit}: {error}") from error
        if sources != expected:
            raise ValueError(f"{ref}@{commit}: extra data disagrees with the commit. Run update-flatpaks")

        for source, path in zip(sources, revision.get("extraDataPaths", []), strict=True):
            payload = Path(path)
            name = source["name"]
            if not payload.is_file() or payload.stat().st_size != source["downloadSize"]:
                raise ValueError(f"{ref}@{commit}: wrong size or missing extra-data payload {name}")
            target = cache / source["sha256"] / name
            if not target.is_symlink():
                target.parent.mkdir(parents=True, exist_ok=True)
                target.symlink_to(payload)

        if ref.startswith("app/"):
            apps.append(ref)
        else:
            dependency = None
            if sources:
                _, root, _ = repo.read_commit(commit)
                if root.resolve_relative_path("files/bin/apply_extra").query_exists():
                    config = configparser.ConfigParser(interpolation=None, strict=False)
                    config.read_string(metadata.lookup_value("xa.metadata", None).get_string())
                    if not config.getboolean("Extra Data", "NoRuntime", fallback=False):
                        runtime = config.get("Runtime", "runtime", fallback=None)
                        runtime = runtime or config.get("ExtensionOf", "runtime", fallback=None)
                        if runtime and f"runtime/{runtime}" in revisions:
                            dependency = f"runtime/{runtime}"
            runtimes.add(ref, *([dependency] if dependency else []))
    return list(runtimes.static_order()) + apps


def main():
    import gi
    gi.require_version("OSTree", "1.0")
    from gi.repository import Gio, GLib, OSTree

    action, revisions_path, archive, output = sys.argv[1:]
    revisions = json.loads(Path(revisions_path).read_text())

    def open_repo(path):
        repo = OSTree.Repo.new(Gio.File.new_for_path(str(path)))
        repo.open()
        return repo

    archive = open_repo(archive)
    output = Path(output)
    if action == "stage":
        for ref in install_order(revisions, archive, output):
            _, commit = archive.resolve_rev(ref, False)
            print(f"{ref}\t{commit}")
    elif action == "clean" and any(revision.get("extraData") for revision in revisions.values()):
        # Restore the original detached metadata (including signatures). Flatpak's
        # temporary copy of the raw download is only needed during deployment.
        repo = open_repo(output / "repo")
        for ref, revision in revisions.items():
            if revision.get("extraData"):
                _, commit = archive.resolve_rev(ref, False)
                _, original = archive.read_commit_detached_metadata(commit)
                if original is not None:
                    original = GLib.VariantDict.new(original)
                    original.remove(DETACHED_DATA)
                    original = original.end()
                repo.write_commit_detached_metadata(commit, original)
        shutil.rmtree(output / "extra-data")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(f"Flakepak extra data: {error}")
