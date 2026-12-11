"""Build a Firefox-family systemconfig extension directory.

The directory provides an AutoConfig script that reconciles the declared
add-ons in every profile. Firefox-based Flatpaks mount it at their
systemconfig extension point, which is Gecko's system config directory, for
example /app/etc/firefox or /app/etc/zen.
"""

import hashlib
import json
import shutil
import sys
import zipfile
from pathlib import Path


def build(out, addons, autoconfig):
    preferences = out / "defaults/pref"
    preferences.mkdir(parents=True)
    records = []
    for addon in addons:
        addon_id, source = addon["id"], Path(addon["path"])
        try:
            with zipfile.ZipFile(source) as xpi:
                manifest = json.loads(xpi.read("manifest.json"))
            for key in ("browser_specific_settings", "applications"):
                declared = manifest.get(key, {}).get("gecko", {}).get("id")
                if declared is not None and declared != addon_id:
                    raise ValueError(f"XPI declares add-on ID {declared!r}")
            with source.open("rb") as file:
                digest = hashlib.file_digest(file, "sha256").hexdigest()
        except (OSError, zipfile.BadZipFile, KeyError, ValueError, AttributeError) as error:
            raise ValueError(f"{addon_id}: invalid XPI at {source}: {error}") from error
        relative = f"flakepak-addons/{addon_id}/{digest}.xpi"
        target = out / relative
        target.parent.mkdir(parents=True)
        shutil.copyfile(source, target)
        records.append({
            "id": addon_id,
            "file": relative,
            "privateBrowsing": addon.get("privateBrowsing"),
        })

    (preferences / "flakepak.js").write_text(
        'pref("general.config.filename", "flakepak.cfg");\n'
        'pref("general.config.obscure_value", 0);\n'
        'pref("general.config.sandbox_enabled", false);\n',
        encoding="utf-8",
    )
    shutil.copyfile(autoconfig, out / "flakepak.cfg")
    (out / "flakepak-addons.json").write_text(json.dumps(records) + "\n", encoding="utf-8")


if __name__ == "__main__":
    try:
        _, out, addons, autoconfig = sys.argv
        build(Path(out), json.loads(Path(addons).read_text()), autoconfig)
    except (KeyError, OSError, ValueError) as error:
        sys.exit(f"Flakepak Firefox system config: {error}")
