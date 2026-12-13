import copy
import gzip
import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import Mock, patch

from extra_data import SOURCES, valid_sources
from flakepak_update import Resolver as FlatpakResolver
from flakepak_update import UpdateError, extension_point, normalize, read_json, show_changes, update, validate, write_atomic

ALPHA = "org.example.Alpha"
BETA = "org.example.Beta"
RUNTIME = "runtime/org.example.Platform/x86_64/1"
REMOTE = {"name": "flathub", "url": "https://dl.flathub.org/repo/"}


def revision(char, version=None):
    result = {
        "commit": char * 64,
        "contentChecksum": "a" * 64,
        "narHash": "sha256-" + "a" * 43 + "=",
        "provider": "flathub",
    }
    if version is not None:
        result["metadata"] = {"version": version}
    return result


def app(app_id, request):
    return {"primary": f"app/{app_id}/x86_64/stable", "request": request, "runtime": RUNTIME, "related": []}


class Resolver:
    def __init__(self, runtime=None):
        self.runtime = runtime or revision("3")
        self.calls = []
        self.backfilled = []

    def retained_license(self, app_id, app, revision, recipe):
        self.backfilled.append((app_id, revision["commit"]))
        return "MIT"

    def resolve(self, app_id, request, recipe):
        self.calls.append(app_id)
        entry = app(app_id, request)
        version = request["pin"]["version"] or "2.0"
        return entry, {entry["primary"]: revision("4", version), RUNTIME: self.runtime}


class UpdaterTests(unittest.TestCase):
    def setUp(self):
        self.requests = normalize([{"appId": ALPHA, "pin": {"version": "1.0"}}, BETA], Path("."))
        alpha = app(ALPHA, self.requests[ALPHA][0])
        beta = app(BETA, self.requests[BETA][0])
        self.old = {
            "schemaVersion": 1,
            "remote": REMOTE,
            "applications": {ALPHA: alpha, BETA: beta},
            "revisions": {alpha["primary"]: revision("1", "1.0"), beta["primary"]: revision("2"), RUNTIME: revision("3")},
        }

    def calculate(self, resolver, targets, refresh=False, provider=None):
        return update(self.old, REMOTE, self.requests, set(targets), refresh, provider, lambda: resolver)

    def test_version_pin_and_deduplication(self):
        resolver = Resolver()
        updated = self.calculate(resolver, [ALPHA, BETA])
        self.assertEqual(resolver.calls, [BETA])
        self.assertEqual(resolver.backfilled, [(ALPHA, "1" * 64)])
        self.assertEqual(updated["applications"][ALPHA], self.old["applications"][ALPHA])
        self.assertEqual(len(updated["revisions"]), 3)
        self.assertEqual(updated["revisions"][RUNTIME], self.old["revisions"][RUNTIME])
        ref = updated["applications"][ALPHA]["primary"]
        self.assertEqual(updated["revisions"][ref], {
            **self.old["revisions"][ref],
            "metadata": {"version": "1.0", "projectLicense": "MIT"},
        })
        with redirect_stdout(io.StringIO()) as output:
            show_changes(self.old, updated)
        self.assertIn(f"{ref}: project license 'unrecorded' -> 'MIT'", output.getvalue())

    def test_refresh_version_pin(self):
        resolver = Resolver()
        updated = self.calculate(resolver, [ALPHA], refresh=True)
        self.assertEqual(resolver.calls, [ALPHA])
        self.assertEqual(updated["revisions"][app(ALPHA, {})["primary"]]["metadata"]["version"], "1.0")

    def test_commit_pin_cannot_be_refreshed(self):
        ref = self.old["applications"][ALPHA]["primary"]
        pin = self.requests[ALPHA][0]["pin"]
        pin["commit"] = self.old["revisions"][ref]["commit"]
        resolver = Resolver()
        updated = self.calculate(resolver, [ALPHA], refresh=True)
        self.assertEqual(updated["revisions"][ref]["commit"], pin["commit"])
        self.assertEqual(resolver.backfilled, [(ALPHA, pin["commit"])])
        self.assertEqual(resolver.calls, [])
        self.old = updated
        self.assertEqual(self.calculate(resolver, [ALPHA], refresh=True), updated)
        self.assertEqual(len(resolver.backfilled), 1)

    def test_discovery_prefetches_recipe_submodules_and_locks_the_fetch_mode(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = root / "archive"
            archive.mkdir()
            (archive / ".gitmodules").touch()
            full_tree = root / "full"
            full_tree.mkdir()
            manifest = BETA + ".json"
            (full_tree / manifest).touch()
            resolver = object.__new__(FlatpakResolver)
            resolver.github_tree = Mock(side_effect=[(archive, "archive-hash"), (full_tree, "full-hash")])
            sha = "a" * 40
            with (
                patch("flakepak_update.urlopen") as urlopen,
                patch("flakepak_update.run") as run,
            ):
                urlopen.return_value.__enter__.return_value = io.StringIO('{"sha": "' + sha + '"}')
                fallback = resolver.discover_recipe(BETA, "Signed build (aaaaaaa)")
            self.assertEqual(resolver.github_tree.call_args_list[-1].kwargs, {"fetch_submodules": True})
            self.assertEqual(run.call_args.args[-3:], (str(full_tree), manifest, BETA))
            self.assertEqual(fallback["treeHash"], "full-hash")
            self.assertIs(fallback["fetchSubmodules"], True)
            self.assertEqual(fallback["confidence"], "subject-and-app-id")

            resolver.github_tree = Mock(return_value=(full_tree, "full-hash"))
            self.assertEqual(resolver.locked_github_tree(BETA, fallback), full_tree)
            resolver.github_tree.assert_called_once_with(
                BETA, sha, fetch_submodules=True, tree_hash="full-hash"
            )

    def test_binary_update_skips_historical_discovery_for_apps_with_extra_data(self):
        resolver = object.__new__(FlatpakResolver)
        resolver.old_revisions = self.old["revisions"]
        resolver.old_apps = self.old["applications"]
        ref = self.old["applications"][BETA]["primary"]
        resolver.transaction = Mock(return_value={ref: "2" * 64, RUNTIME: "3" * 64})
        extra = [{"name": "payload"}]
        resolver.signed_metadata = Mock(side_effect=[
            ({SOURCES: extra, "xa.metadata": "[Application]\nruntime=org.example.Platform/x86_64/1"},
             None, "Signed build (aaaaaaa)"),
            ({}, None, "Runtime build"),
        ])
        resolver.app_metadata = Mock(return_value={"version": "2.0"})
        resolver.discover_recipe = Mock()
        resolver.revision = Mock(return_value=revision("2"))
        updated, _ = resolver.resolve(BETA, self.requests[BETA][0], None)
        self.assertNotIn("fallback", updated)
        resolver.discover_recipe.assert_not_called()
        resolver.revision.assert_any_call(ref, "2" * 64, {"version": "2.0"}, extra)

    def test_explicit_historical_fallback_reports_unsupported_extra_data(self):
        previous = self.old["applications"][BETA]
        self.old["revisions"][previous["primary"]]["extraData"] = [{"name": "payload"}]
        resolver = object.__new__(FlatpakResolver)
        resolver.discover_recipe = Mock()
        with self.assertRaisesRegex(UpdateError, "does not support Flatpak extra data"):
            resolver.resolve_manifest(BETA, self.requests[BETA][0], None, previous, self.old)
        resolver.discover_recipe.assert_not_called()

    def test_manifest_transition_retries_discovery_from_locked_signed_commit(self):
        previous = self.old["applications"][BETA]
        previous["fallback"] = {"confidence": "unverified", "candidateRevision": "badcafe"}
        resolver = object.__new__(FlatpakResolver)
        resolver.signed_metadata = Mock(return_value=({}, None, "Signed build (1234567)"))
        resolver.discover_recipe = Mock(return_value={
            "revision": "1" * 40,
            "treeHash": "tree-hash",
            "manifest": BETA + ".json",
            "confidence": "subject-and-app-id",
        })
        resolver.github_tree = Mock(return_value=(Path("/historical"), "tree-hash"))
        resolver.directory = Path(".")
        unchanged = copy.deepcopy(self.old)
        with (
            patch.dict("os.environ", {"FLAKEPAK_BUILDER": "flatpak-builder"}),
            patch("flakepak_update.run", side_effect=UpdateError("stop before prefetch")) as run,
            self.assertRaisesRegex(UpdateError, "stop before prefetch"),
        ):
            resolver.resolve_manifest(BETA, self.requests[BETA][0], None, previous, self.old)
        resolver.signed_metadata.assert_called_once_with(previous["primary"], "2" * 64)
        resolver.discover_recipe.assert_called_once_with(BETA, "Signed build (1234567)")
        resolver.github_tree.assert_called_once_with(BETA, "1" * 40)
        run.assert_called_once_with("flatpak-builder", "--show-manifest", f"/historical/{BETA}.json", cwd=Path("."))
        self.assertEqual(self.old, unchanged)

    def sdk_extension_resolver(self, published):
        sdk = "runtime/org.example.Sdk/x86_64/1"
        sdk_metadata = ("[Runtime]\nname=org.example.Sdk\n\n"
                        "[Extension org.example.Sdk.Extension]\ndirectory=lib/sdk\n"
                        "subdirectories=true\nversions=25.08;24.08\n")
        resolver = object.__new__(FlatpakResolver)
        resolver.directory = Path(".")
        resolver.glib = Mock(Error=type("GLibError", (Exception,), {}))

        def transaction(ref):
            if ref.startswith("runtime/org.example.Sdk.Extension.") and ref not in published:
                raise UpdateError(f"{ref} not found")
            return {ref: ref[-1] * 64}

        resolver.transaction = Mock(side_effect=transaction)
        resolver.signed_metadata = Mock(side_effect=lambda ref, commit: (
            {"xa.metadata": sdk_metadata} if ref == sdk else {}, None, ""))
        resolver.revision = Mock(side_effect=lambda ref, commit: {"commit": commit, "provider": "flathub"})
        resolver.probe_manifest_hash = Mock(return_value="source-hash")
        resolver.manifest_build = Mock(side_effect=UpdateError("stop before build"))
        manifest = {"runtime": "org.example.Platform", "sdk": "org.example.Sdk", "runtime-version": "1",
                    "sdk-extensions": ["org.example.Sdk.Extension.tool"]}
        return resolver, sdk, manifest

    def resolve_with_manifest(self, resolver, manifest):
        with (
            patch.dict("os.environ", {"FLAKEPAK_BUILDER": "flatpak-builder"}),
            patch("flakepak_update.run", return_value=CompletedProcess([], 0, json.dumps(manifest))),
        ):
            resolver.resolve_manifest(ALPHA, {"provider": "manifest"},
                                      {"src": "/recipe", "manifest": ALPHA + ".yml"}, None, self.old)

    def test_manifest_pins_sdk_extensions_as_build_dependencies(self):
        extension = "runtime/org.example.Sdk.Extension.tool/x86_64/24.08"
        resolver, sdk, manifest = self.sdk_extension_resolver({extension})
        with self.assertRaisesRegex(UpdateError, "stop before build"):
            self.resolve_with_manifest(resolver, manifest)
        built = resolver.manifest_build.call_args.args[1]
        # 25.08 is listed first but unpublished, so 24.08 is pinned.
        self.assertEqual(set(built["buildRevisions"]), {RUNTIME, sdk, extension})
        self.assertEqual(built["buildRevisions"][extension]["commit"], "8" * 64)
        resolver.signed_metadata.assert_any_call(sdk, "1" * 64)

    def test_manifest_reports_unpublished_sdk_extension(self):
        resolver, sdk, manifest = self.sdk_extension_resolver(set())
        with self.assertRaisesRegex(UpdateError, "org.example.Sdk.Extension.tool is not published for "
                                                 f"{sdk} on branch 25.08 or 24.08"):
            self.resolve_with_manifest(resolver, manifest)
        resolver.manifest_build.assert_not_called()

    def test_manifest_rejects_sdk_extension_without_point(self):
        resolver, _, manifest = self.sdk_extension_resolver(set())
        manifest["sdk-extensions"] = ["org.other.Extension"]
        with self.assertRaisesRegex(UpdateError, "no extension point"):
            self.resolve_with_manifest(resolver, manifest)

    def test_retained_manifest_reads_its_output(self):
        locked = {
            "treeHash": "recipe-hash",
            "sourceCacheHash": "source-hash",
            "buildRevisions": {RUNTIME: revision("3")},
        }
        app_entry = {**self.old["applications"][ALPHA], "recipe": locked}
        primary = {**revision("1", "1.0"), "provider": "manifest"}
        resolver = object.__new__(FlatpakResolver)
        resolver.old_revisions = {app_entry["primary"]: revision("2", "2.0")}
        resolver.manifest_build = Mock(return_value=CompletedProcess([], 0, "/built\n"))
        with patch("flakepak_update.run", side_effect=[
            CompletedProcess([], 0, primary["commit"] + "\n"),
            CompletedProcess([], 0, gzip.compress(
                f"<component><id>{ALPHA}</id><project_license>Apache-2.0</project_license></component>".encode()
            )),
        ]) as run:
            self.assertEqual(resolver.retained_license(ALPHA, app_entry, primary, {"src": "/locked"}), "Apache-2.0")
        resolver.manifest_build.assert_called_once_with(ALPHA, {**locked, "src": "/locked"}, "build")
        self.assertEqual(run.call_args.args[1:4], ("--repo=/built/repo", "cat", primary["commit"]))

    def test_app_metadata_keeps_version_and_falls_back_to_metainfo(self):
        resolver = object.__new__(FlatpakResolver)
        resolver.old_revisions = {}
        ref = self.old["applications"][ALPHA]["primary"]
        catalog = gzip.compress(
            f'<components><component><id>{ALPHA}</id><releases><release version="1.0"/></releases>'
            '</component></components>'.encode()
        )
        metainfo = (
            f"<component><id>{ALPHA}.desktop</id><metadata_license>CC0-1.0</metadata_license>"
            "<project_license>LicenseRef-proprietary=https://example.org/license</project_license></component>"
        ).encode()
        with patch("flakepak_update.run", side_effect=[
            CompletedProcess([], 0, catalog), CompletedProcess([], 0, metainfo)
        ]) as run:
            result = resolver.app_metadata(ref, "1" * 64, Path("/repo"))
        self.assertEqual(result, {
            "version": "1.0", "projectLicense": "LicenseRef-proprietary=https://example.org/license",
        })
        self.assertEqual(run.call_args.args[3:], ("1" * 64, f"/files/share/metainfo/{ALPHA}.metainfo.xml"))

    def test_app_metadata_records_missing_license(self):
        resolver = object.__new__(FlatpakResolver)
        resolver.old_revisions = {}
        ref = self.old["applications"][ALPHA]["primary"]
        with patch("flakepak_update.run", return_value=CompletedProcess([], 1, b"")):
            self.assertEqual(resolver.app_metadata(ref, "1" * 64, Path("/repo")), {"projectLicense": None})

    def test_target_cannot_overwrite_shared_runtime(self):
        previous = copy.deepcopy(self.old)
        with self.assertRaisesRegex(UpdateError, "shared ref"):
            self.calculate(Resolver(revision("5")), [BETA])
        self.assertEqual(self.old, previous)

    def test_stale_request_requires_explicit_update(self):
        self.requests[BETA][0]["pin"]["version"] = "2.0"
        requests_in_lock = copy.deepcopy(self.old["applications"][BETA]["request"])
        requests_in_lock["pin"]["version"] = None
        self.old["applications"][BETA]["request"] = requests_in_lock
        with self.assertRaisesRegex(UpdateError, "stale lock"):
            self.calculate(Resolver(), [ALPHA])

    def test_atomic_write_detects_a_concurrent_update(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "flatpak.lock.json"
            write_atomic(path, self.old, None)
            previous = path.read_bytes()
            path.write_text("another updater")
            with self.assertRaisesRegex(UpdateError, "changed during resolution"):
                write_atomic(path, self.old, previous)
            self.assertEqual(path.read_text(), "another updater")

    def test_reject_duplicate_json_keys(self):
        with self.assertRaisesRegex(UpdateError, "Duplicate JSON key"):
            read_json('{"commit": "a", "commit": "b"}')

    def test_extra_data_lock_validation(self):
        source = {"name": "fixture.payload", "url": "https://example.invalid/fixture.payload",
                  "sha256": "a" * 64, "downloadSize": 123, "installedSize": 0}
        self.old["revisions"][RUNTIME]["extraData"] = [source]
        validate(self.old, REMOTE)
        for overrides in [{"name": "../payload"}, {"url": "file:///payload"},
                          {"url": "https://user@example.invalid/payload"},
                          {"url": "https://example.invalid/payload#fragment"}, {"downloadSize": True}]:
            with self.subTest(overrides=overrides):
                self.assertFalse(valid_sources([{**source, **overrides}]))
        self.assertFalse(valid_sources([source, source]))

    def test_extra_data_cannot_change_for_a_retained_shared_ref(self):
        same_revision = revision("3")
        same_revision["extraData"] = [{
            "name": "fixture.payload", "url": "https://example.invalid/fixture.payload",
            "sha256": "a" * 64, "downloadSize": 123, "installedSize": 0,
        }]
        with self.assertRaisesRegex(UpdateError, "shared ref"):
            self.calculate(Resolver(same_revision), [BETA])



PLATFORM = "runtime/org.example.Platform/x86_64/25.08"
PLATFORM_METADATA = """[Runtime]
name=org.example.Platform

[Extension org.example.Platform.VAAPI]
directory = lib/vaapi
no-autodownload = true

[Extension org.example.Platform.GStreamer]
directory = lib/gstreamer
subdirectories = true
no-autodownload = true

[Extension org.example.Platform.GStreamer.special]
directory = lib/special
"""
APP_METADATA = """[Application]
name=org.example.Studio

[Extension org.example.Studio.Plugin]
directory=plugins
subdirectories=true
no-autodownload=true
versions=stable;test
"""
DECLARATIONS = [("app/org.example.Studio/x86_64/stable", APP_METADATA), (PLATFORM, PLATFORM_METADATA)]


class ExtensionTests(unittest.TestCase):
    def test_exact_point_defaults_to_declaring_branch(self):
        self.assertEqual(extension_point("org.example.Platform.VAAPI", DECLARATIONS), (PLATFORM, ["25.08"]))

    def test_subdirectories_point_matches_by_prefix(self):
        self.assertEqual(extension_point("org.example.Platform.GStreamer.openmpt", DECLARATIONS),
                         (PLATFORM, ["25.08"]))

    def test_exact_point_wins_over_prefix(self):
        self.assertEqual(extension_point("org.example.Platform.GStreamer.special", DECLARATIONS),
                         (PLATFORM, ["25.08"]))

    def test_listed_branches_keep_their_order(self):
        self.assertEqual(extension_point("org.example.Studio.Plugin.Gstreamer", DECLARATIONS),
                         ("app/org.example.Studio/x86_64/stable", ["stable", "test"]))

    def test_prefix_requires_subdirectories(self):
        with self.assertRaisesRegex(UpdateError, "no extension point"):
            extension_point("org.example.Platform.VAAPI.Intel", DECLARATIONS)

    def test_normalize_records_sorted_extensions(self):
        requests = normalize([{"appId": ALPHA, "extensions": ["org.example.B", "org.example.A"]}], Path("."))
        self.assertEqual(requests[ALPHA][0]["extensions"], ["org.example.A", "org.example.B"])
        self.assertNotIn("extensions", normalize([BETA], Path("."))[BETA][0])

    def test_normalize_rejects_invalid_extensions(self):
        for extensions in (["bad"], ["org.example.A", "org.example.A"], "org.example.A"):
            with self.assertRaisesRegex(UpdateError, "distinct Flatpak extension IDs"):
                normalize([{"appId": ALPHA, "extensions": extensions}], Path("."))

    def test_lock_validation_requires_requested_extensions(self):
        request = normalize([{"appId": ALPHA, "extensions": ["org.example.Platform.VAAPI"]}], Path("."))[ALPHA][0]
        entry = app(ALPHA, request)
        lock = {"schemaVersion": 1, "remote": REMOTE, "applications": {ALPHA: entry},
                "revisions": {entry["primary"]: revision("1"), RUNTIME: revision("3")}}
        with self.assertRaisesRegex(UpdateError, "requested extension org.example.Platform.VAAPI is missing"):
            validate(lock, REMOTE)
        extension = "runtime/org.example.Platform.VAAPI/x86_64/1"
        entry["related"] = [extension]
        lock["revisions"][extension] = revision("5")
        validate(lock, REMOTE)

    def test_add_extensions_tries_listed_branches_in_order(self):
        published = "runtime/org.example.Studio.Plugin.Gstreamer/x86_64/test"

        class Flathub:
            glib = type("GLib", (), {"Error": RuntimeError})
            tried = []

            def transaction(self, ref):
                self.tried.append(ref)
                if ref != published:
                    raise RuntimeError("not found")
                return {ref: "c" * 64}

            def signed_metadata(self, ref, commit):
                return {}, None, ""

            def revision(self, ref, commit, app_metadata=None, extra_data=None):
                return revision("c")

        flathub = Flathub()
        entry = {"primary": "app/org.example.Studio/x86_64/stable", "runtime": PLATFORM, "related": []}
        revisions = {}
        FlatpakResolver.add_extensions(flathub, entry, revisions, DECLARATIONS,
                                       ["org.example.Studio.Plugin.Gstreamer"])
        self.assertEqual(flathub.tried, [published.replace("/test", "/stable"), published])
        self.assertEqual(entry["related"], [published])
        self.assertIn(published, revisions)

    def test_add_extensions_reports_unpublished_extensions(self):
        class Flathub:
            glib = type("GLib", (), {"Error": RuntimeError})

            def transaction(self, ref):
                raise RuntimeError("not found")

        entry = {"primary": "app/org.example.Studio/x86_64/stable", "runtime": PLATFORM, "related": []}
        with self.assertRaisesRegex(UpdateError, "not published for .* on branch 25.08"):
            FlatpakResolver.add_extensions(Flathub(), entry, {}, DECLARATIONS, ["org.example.Platform.VAAPI"])


if __name__ == "__main__":
    unittest.main()
