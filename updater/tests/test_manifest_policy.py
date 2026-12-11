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
            with self.assertRaisesRegex(ValueError, "requires SHA-256"):
                validate(path, "app.yml", "org.example.App")
