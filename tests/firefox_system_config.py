import hashlib
import importlib.util
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("firefox_system_config", sys.argv.pop())
config = importlib.util.module_from_spec(spec)
spec.loader.exec_module(config)


class FirefoxSystemConfigTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.out = self.root / "out"
        self.autoconfig = self.root / "autoconfig.js"
        self.autoconfig.write_text("// AutoConfig\n")
        self.addon = self.root / "addon.xpi"
        self.addon_id = "test@example.org"
        with zipfile.ZipFile(self.addon, "w") as xpi:
            xpi.writestr("manifest.json", json.dumps({
                "browser_specific_settings": {"gecko": {"id": self.addon_id}},
            }))

    def test_content_and_root(self):
        config.build(self.out, [{"id": self.addon_id, "path": self.addon}], self.autoconfig)
        digest = hashlib.sha256(self.addon.read_bytes()).hexdigest()
        target = f"flakepak-addons/{self.addon_id}/{digest}.xpi"
        self.assertEqual((self.out / target).read_bytes(), self.addon.read_bytes())
        self.assertEqual(
            json.loads((self.out / "flakepak-addons.json").read_text()),
            [{"id": self.addon_id, "file": target, "privateBrowsing": None}],
        )
        self.assertEqual((self.out / "flakepak.cfg").read_text(), "// AutoConfig\n")

    def test_private_browsing(self):
        config.build(
            self.out,
            [{"id": self.addon_id, "path": self.addon, "privateBrowsing": True}],
            self.autoconfig,
        )
        [record] = json.loads((self.out / "flakepak-addons.json").read_text())
        self.assertIs(record["privateBrowsing"], True)

    def test_empty_addon_list_still_loads_autoconfig(self):
        config.build(self.out, [], self.autoconfig)
        self.assertEqual((self.out / "flakepak-addons.json").read_text(), "[]\n")
        self.assertTrue((self.out / "defaults/pref/flakepak.js").is_file())

    def test_mismatched_id(self):
        with self.assertRaisesRegex(ValueError, "XPI declares add-on ID"):
            config.build(self.out, [{"id": "other@example.org", "path": self.addon}], self.autoconfig)


if __name__ == "__main__":
    unittest.main()
