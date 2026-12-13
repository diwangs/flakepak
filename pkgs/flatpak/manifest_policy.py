"""Validate a local Flatpak recipe before the source stage can use the network."""

import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

import yaml

# A Flatpak ID: at least two dot-separated elements.
EXTENSION_ID = r"[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*)+"


def local_path(root, parent, relative):
    path = Path(relative)
    if path.is_absolute():
        raise ValueError(f"absolute path {relative!r}")
    resolved = (parent / path).resolve(strict=True)
    if not resolved.is_relative_to(root):
        raise ValueError(f"path {relative!r} escapes {root}")
    return resolved


def load(root, parent, filename):
    path = local_path(root, parent, filename)
    # Match flatpak-builder's format selection for manifests and includes.
    parser = yaml.safe_load if filename.endswith((".yml", ".yaml")) else json.loads
    return parser(path.read_text(encoding="utf-8")), path.parent


def modules(root, parent, entries, active):
    for entry in entries:
        if isinstance(entry, str):
            path = local_path(root, parent, entry)
            if path in active:
                raise ValueError(f"recursive manifest include {path}")
            module, parent_dir = load(root, parent, entry)
            modules(root, parent_dir, [module], active | {path})
            continue
        if not isinstance(entry, dict):
            raise ValueError("module entries must be mappings or relative paths")
        for source in entry.get("sources", []):
            sources(root, parent, source, active)
        modules(root, parent, entry.get("modules", []), active)


def sources(root, parent, source, active):
    if isinstance(source, str):
        path = local_path(root, parent, source)
        if path in active:
            raise ValueError(f"recursive source include {path}")
        entries, parent_dir = load(root, parent, source)
        for entry in entries:
            sources(root, parent_dir, entry, active | {path})
        return
    kind = source.get("type")
    if kind not in {"archive", "file", "git", "patch", "shell", "script", "inline", "dir"}:
        raise ValueError(f"unsupported source type {kind!r}")
    if "path" in source:
        local_path(root, parent, source["path"])
    for path in source.get("paths", []):
        local_path(root, parent, path)
    url = source.get("url")
    mirrors = source.get("mirror-urls", [])
    if mirrors and not url:
        raise ValueError("mirror URLs require a primary URL")
    if url:
        for address in [url, *mirrors]:
            if not address.startswith("https://") or not urlsplit(address).hostname:
                raise ValueError(f"source URL requires HTTPS: {address}")
        if kind == "git":
            if not re.fullmatch("[0-9a-f]{40}", source.get("commit", "")):
                raise ValueError(f"Git source requires a full Git commit: {url}")
        elif not (re.fullmatch("[0-9a-fA-F]{64}", source.get("sha256", ""))
                  or re.fullmatch("[0-9a-fA-F]{128}", source.get("sha512", ""))):
            raise ValueError(f"remote source requires SHA-256 or SHA-512: {url}")


def validate(root, manifest, app_id):
    root = root.resolve(strict=True)
    path = local_path(root, root, manifest)
    recipe, parent = load(root, root, manifest)
    declared_id = recipe.get("id", recipe.get("app-id"))
    if declared_id != app_id:
        raise ValueError(f"manifest declares {declared_id!r}, expected {app_id!r}")
    if recipe.get("branch", "stable") != "stable":
        raise ValueError("only the stable application branch is supported")
    if recipe.get("add-build-extensions"):
        raise ValueError("add-build-extensions are not supported in the manifest builder")
    extensions = recipe.get("sdk-extensions", [])
    if not isinstance(extensions, list):
        raise ValueError("sdk-extensions must be a list")
    for extension in extensions:
        if not isinstance(extension, str) or not re.fullmatch(EXTENSION_ID, extension):
            raise ValueError(f"invalid SDK extension ID {extension!r}")
    for candidate in root.rglob("*"):
        if candidate.is_symlink() and not candidate.resolve(strict=True).is_relative_to(root):
            raise ValueError(f"source symlink {candidate} escapes {root}")
    modules(root, parent, recipe.get("modules", []), {path})


if __name__ == "__main__":
    try:
        validate(Path(sys.argv[1]), sys.argv[2], sys.argv[3])
    except (ValueError, OSError, TypeError, AttributeError, yaml.YAMLError) as error:
        sys.exit(f"Manifest {sys.argv[2]} for {sys.argv[3]}: {error}")
