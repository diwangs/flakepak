import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("stage_extensions", sys.argv.pop())
extensions = importlib.util.module_from_spec(spec)
spec.loader.exec_module(extensions)

APP = "org.example.Browser"
POINT = f"{APP}.systemconfig"
REFS = [f"app/{APP}/x86_64/stable"]


class StageExtensionsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.installation = self.root / "installation"
        self.deployment = self.installation / f"app/{APP}/x86_64/stable/active"
        (self.deployment / "files/etc/browser").mkdir(parents=True)
        self.source = self.root / "source"
        self.source.mkdir()
        (self.source / "config.txt").write_text("managed\n")

    def declare(self, *lines):
        self.deployment.joinpath("metadata").write_text(
            "\n".join([f"[Application]\nname={APP}\n", f"[Extension {POINT}]", *lines]) + "\n"
        )

    def stage(self):
        extensions.stage(self.installation, POINT, self.source, REFS)

    def test_stages_at_declared_branch(self):
        self.declare("directory=etc/browser", "no-autodownload=true", "version=1.0")
        self.stage()
        staged = self.installation / f"extension/{POINT}/x86_64/1.0/config.txt"
        self.assertEqual(staged.read_text(), "managed\n")

    def test_defaults_to_declaring_branch(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        self.stage()
        self.assertTrue((self.installation / f"extension/{POINT}/x86_64/stable").is_dir())

    def test_links_source(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        self.stage()
        staged = self.installation / f"extension/{POINT}/x86_64/stable"
        self.assertTrue(staged.is_symlink())
        self.assertEqual(staged.readlink(), self.source)

    def test_rejects_links_inside(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        target = self.root / "target.txt"
        target.write_text("linked\n")
        (self.source / "link.txt").symlink_to(target)
        with self.assertRaisesRegex(ValueError, "is a symlink"):
            self.stage()

    def test_undeclared_point(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        with self.assertRaisesRegex(ValueError, "no extension point for"):
            extensions.stage(self.installation, "org.example.Other.systemconfig", self.source, REFS)

    def test_requires_no_autodownload(self):
        self.declare("directory=etc/browser")
        with self.assertRaisesRegex(ValueError, "not as an extension point Flakepak can fill"):
            self.stage()

    def test_exact_id_on_subdirectories_point_needs_a_name(self):
        self.declare("directory=etc/browser", "no-autodownload=true", "subdirectories=true")
        with self.assertRaisesRegex(ValueError, f"name the extension {POINT}.<name>"):
            self.stage()

    def test_requires_mount_point(self):
        self.declare("directory=etc/missing", "no-autodownload=true")
        with self.assertRaisesRegex(ValueError, "not as an extension point Flakepak can fill"):
            self.stage()

    def test_rejects_enable_if(self):
        self.declare("directory=etc/browser", "no-autodownload=true", "enable-if=active-gl-driver")
        with self.assertRaisesRegex(ValueError, "not as an extension point Flakepak can fill"):
            self.stage()

    def test_uses_first_listed_branch(self):
        self.declare("directory=etc/browser", "no-autodownload=true", "versions=stable;test")
        self.stage()
        self.assertTrue((self.installation / f"extension/{POINT}/x86_64/stable/config.txt").is_file())

    def test_subdirectories_point_takes_named_entries(self):
        self.declare("directory = etc/browser", "subdirectories = true", "versions = stable;test")
        extensions.stage(self.installation, f"{POINT}.Plugin", self.source, REFS)
        staged = self.installation / f"extension/{POINT}.Plugin/x86_64/stable/config.txt"
        self.assertEqual(staged.read_text(), "managed\n")

    def test_prefix_requires_subdirectories(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        with self.assertRaisesRegex(ValueError, "no extension point for"):
            extensions.stage(self.installation, f"{POINT}.Plugin", self.source, REFS)

    def test_exact_point_wins_over_subdirectories_prefix(self):
        self.deployment.joinpath("metadata").write_text(
            f"[Application]\nname={APP}\n\n"
            f"[Extension {APP}]\ndirectory=etc/missing\nsubdirectories=true\n\n"
            f"[Extension {POINT}]\ndirectory=etc/browser\nno-autodownload=true\nversion=exact\n"
        )
        self.stage()
        self.assertTrue((self.installation / f"extension/{POINT}/x86_64/exact").is_dir())

    def test_rejects_managed_runtime(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        (self.installation / f"runtime/{POINT}/x86_64/stable").mkdir(parents=True)
        with self.assertRaisesRegex(ValueError, "managed Flatpak runtime"):
            self.stage()

    def test_only_searches_the_given_refs(self):
        self.declare("directory=etc/browser", "no-autodownload=true")
        other = self.installation / "app/org.example.Other/x86_64/stable/active"
        other.mkdir(parents=True)
        (other / "metadata").write_text("[Application]\nname=org.example.Other\n")
        with self.assertRaisesRegex(ValueError, "no extension point for"):
            extensions.stage(self.installation, POINT, self.source, ["app/org.example.Other/x86_64/stable"])

    def test_rejects_undeployed_ref(self):
        with self.assertRaisesRegex(ValueError, "is not deployed"):
            extensions.stage(self.installation, POINT, self.source, ["runtime/org.example.Missing/x86_64/1"])

    def test_rejects_invalid_id(self):
        with self.assertRaisesRegex(ValueError, "invalid extension ID"):
            extensions.stage(self.installation, "../escape", self.source, REFS)


if __name__ == "__main__":
    unittest.main()
