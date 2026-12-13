import os
import runpy
import tempfile
import unittest
from pathlib import Path

# The package build sets FLAKEPAK_MANIFEST_POLICY, since its source holds only
# the updater. In a checkout, use the policy from the repository.
POLICY = os.environ.get(
    "FLAKEPAK_MANIFEST_POLICY",
    str(Path(__file__).resolve().parents[2] / "pkgs/flatpak/manifest_policy.py"),
)
validate = runpy.run_path(POLICY)["validate"]


class ManifestPolicyTests(unittest.TestCase):
    def test_tab_indented_json_manifest_and_includes(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.json").write_text(
                '{\n\t"app-id": "org.example.App",\n\t"modules": ["module.json"]\n}\n'
            )
            (path / "module.json").write_text(
                '{\n\t"name": "example",\n\t"sources": ["sources.json"]\n}\n'
            )
            (path / "sources.json").write_text('[\n\t{"type": "file", "path": "data.txt"}\n]\n')
            (path / "data.txt").touch()
            validate(path, "app.json", "org.example.App")

    def test_wrong_app_id(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text("id: org.example.Other\n")
            with self.assertRaisesRegex(ValueError, "expected 'org.example.App'"):
                validate(path, "app.yml", "org.example.App")

    def test_symlink_escape(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "outside.yml").write_text("id: org.example.App\n")
            recipe = root / "recipe"
            recipe.mkdir()
            (recipe / "app.yml").symlink_to(root / "outside.yml")
            with self.assertRaisesRegex(ValueError, "escapes"):
                validate(recipe, "app.yml", "org.example.App")

    def test_unpinned_download(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text(
                "id: org.example.App\nmodules:\n  - name: example\n"
                "    sources:\n      - type: archive\n        url: https://example.org/app.tar.gz\n"
            )
            with self.assertRaisesRegex(ValueError, "requires SHA-256 or SHA-512"):
                validate(path, "app.yml", "org.example.App")

    def test_sha512_download(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text(
                "id: org.example.App\nmodules:\n  - name: example\n"
                "    sources:\n      - type: file\n        url: https://example.org/app.tgz\n"
                f"        sha512: {'a' * 128}\n"
            )
            validate(path, "app.yml", "org.example.App")

    def test_md5_download(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text(
                "id: org.example.App\nmodules:\n  - name: example\n"
                "    sources:\n      - type: file\n        url: https://example.org/app.tgz\n"
                f"        md5: {'a' * 32}\n"
            )
            with self.assertRaisesRegex(ValueError, "requires SHA-256 or SHA-512"):
                validate(path, "app.yml", "org.example.App")

    def test_sdk_extensions(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text(
                "id: org.example.App\nsdk-extensions:\n"
                "  - org.freedesktop.Sdk.Extension.rust-stable\n"
                "  - org.freedesktop.Sdk.Extension.node24\n"
            )
            validate(path, "app.yml", "org.example.App")

    def test_invalid_sdk_extension(self):
        for value in ["sdk-extensions: org.example.Tool", "sdk-extensions: [../escape]",
                      "sdk-extensions: [single]", "sdk-extensions: [{id: org.example.Tool}]"]:
            with self.subTest(value=value), tempfile.TemporaryDirectory() as temp:
                path = Path(temp)
                (path / "app.yml").write_text(f"id: org.example.App\n{value}\n")
                with self.assertRaisesRegex(ValueError, "sdk-extensions must be a list|invalid SDK extension"):
                    validate(path, "app.yml", "org.example.App")

    def test_add_build_extensions(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            (path / "app.yml").write_text(
                "id: org.example.App\nadd-build-extensions:\n"
                "  org.example.Tool:\n    directory: tool\n    version: '1'\n"
            )
            with self.assertRaisesRegex(ValueError, "add-build-extensions are not supported"):
                validate(path, "app.yml", "org.example.App")
