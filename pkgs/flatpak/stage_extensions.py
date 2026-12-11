"""Deploy unmaintained Flatpak extensions into a composed installation.

Each extension belongs to an app and either fills a fixed point that the app
or its runtime declares with `no-autodownload`, or, for a point declared with
`subdirectories=true`, is named `<point>.<name>` and mounted at
`<directory>/<name>`. Flatpak finds the content of
`extension/<id>/<arch>/<branch>` either way.
"""

import configparser
import json
import re
import sys
from pathlib import Path

NAME = r"[A-Za-z0-9_.-]+"


def valid_name(value):
    return re.fullmatch(NAME, value) is not None and value not in {".", ".."}


def extension_points(installation, extension_id, refs):
    """Yield (ref, deployment, point, section) for the given refs declaring a matching point.

    A point matches when its ID equals the extension ID (rank 0), or when it is
    declared with `subdirectories=true` and its ID is a prefix (rank 1). As in
    Flatpak, an exact point wins, so each ref yields its best match only.
    """
    for ref in refs:
        deployment = installation / ref / "active"
        metadata_path = deployment / "metadata"
        if not metadata_path.is_file():
            raise ValueError(f"{ref} is not deployed")
        metadata = configparser.ConfigParser(interpolation=None, delimiters=("=",))
        with metadata_path.open() as file:
            metadata.read_file(file)
        matches = []
        for section in metadata.sections():
            point = section.removeprefix("Extension ")
            if point == section:
                continue
            if point == extension_id:
                matches.append((0, point))
            elif extension_id.startswith(point + ".") and metadata[section].getboolean(
                "subdirectories", False
            ):
                matches.append((1, point))
        if matches:
            _, point = min(matches)
            yield ref, deployment, point, metadata[f"Extension {point}"]


def target(installation, extension_id, refs):
    """Return the (arch, branch) an unmaintained extension must be deployed at."""
    targets = set()
    for ref, deployment, point, section in extension_points(installation, extension_id, refs):
        directory = section.get("directory", "")
        plugin = point != extension_id
        if not plugin and section.getboolean("subdirectories", False):
            raise ValueError(
                f"{ref} declares {extension_id} with subdirectories=true; "
                f"name the extension {extension_id}.<name> to add one entry"
            )
        if (
            (not plugin and not section.getboolean("no-autodownload", False))
            or "enable-if" in section
            or not directory
            or any(part in {"", ".", ".."} for part in directory.split("/"))
            or not (deployment / "files" / directory).is_dir()
        ):
            raise ValueError(
                f"{ref} declares {point}, but not as an extension point Flakepak can fill"
            )
        arch = ref.split("/")[2]
        # Flatpak looks at each listed branch; the first one is enough.
        listed = section.get("versions") or section.get("version") or ref.split("/")[3]
        branch = next((value.strip() for value in listed.split(";") if value.strip()), "")
        if not valid_name(branch):
            raise ValueError(f"{ref} declares {point} with an invalid branch: {listed}")
        targets.add((arch, branch))
    if not targets:
        raise ValueError(f"no extension point for {extension_id} in {' or '.join(refs)}")
    if len(targets) > 1:
        found = ", ".join(f"{arch}/{branch}" for arch, branch in sorted(targets))
        raise ValueError(f"{extension_id} is declared for several branches: {found}")
    return targets.pop()


def stage(installation, extension_id, source, refs):
    if not valid_name(extension_id):
        raise ValueError(f"invalid extension ID {extension_id!r}")
    if not source.is_dir():
        raise ValueError(f"{extension_id}: source {source} is not a directory")
    arch, branch = target(installation, extension_id, refs)
    if (installation / "runtime" / extension_id / arch / branch).exists():
        raise ValueError(f"{extension_id}: a managed Flatpak runtime is already deployed")
    # Flatpak follows a link at the extension's place to its absolute target,
    # but links inside would dangle in the sandbox.
    for path in source.rglob("*"):
        if path.is_symlink():
            raise ValueError(f"{extension_id}: {path} is a symlink; resolve it first")
    destination = installation / "extension" / extension_id / arch / branch
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.symlink_to(source.absolute())


def main(installation, extensions_file):
    """Stage {extension ID: {"source": path, "refs": [app ref, runtime ref]}}."""
    installation = Path(installation)
    for extension_id, entry in sorted(json.loads(Path(extensions_file).read_text()).items()):
        stage(installation, extension_id, Path(entry["source"]), entry["refs"])


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, configparser.Error) as error:
        sys.exit(f"Flakepak extensions: {error}")
