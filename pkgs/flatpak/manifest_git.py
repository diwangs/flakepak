"""Acquire Git commits and write flatpak-builder mirrors from pinned objects."""

import hashlib
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit


COMMIT = re.compile("[0-9a-f]{40}")
GIT_ENV = {
    **os.environ,
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_NO_REPLACE_OBJECTS": "1",
    "GIT_TERMINAL_PROMPT": "0",
}


def git(repo, *args, check=True, **kwargs):
    result = subprocess.run(
        ["git", "-C", repo, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=GIT_ENV, **kwargs,
    )
    if check and result.returncode:
        raise ValueError(result.stderr.decode(errors="replace").strip() or f"git {args[0]} failed")
    return result


def init(repo):
    repo.mkdir(parents=True)
    git(repo, "init", "--bare", "--object-format=sha1", "--initial-branch=main", "--template=", "--quiet")


def acquire(root, url, commit, depth):
    parsed = urlsplit(url)
    if parsed.scheme != "https" or not parsed.hostname:
        raise ValueError(f"Git source requires HTTPS: {url}")
    if not COMMIT.fullmatch(commit) or depth not in {"full", "shallow"}:
        raise ValueError(f"Invalid pinned Git request for {url}: {commit} ({depth})")
    mirror = hashlib.sha256(url.encode()).hexdigest()
    repo = root / mirror / f"{commit}-{depth}"
    if repo.exists():
        return repo

    repo.parent.mkdir(parents=True, exist_ok=True)
    fetch = (
        "-c", "protocol.allow=never", "-c", "protocol.https.allow=always",
        "-c", "http.followRedirects=false", "-c", "fetch.fsckObjects=true",
        "fetch", "--quiet", "--no-recurse-submodules", "--no-tags",
    )
    try:
        with tempfile.TemporaryDirectory(dir=repo.parent) as temp:
            staging = Path(temp) / "repo"
            init(staging)
            shallow = ("--depth=1",) if depth == "shallow" else ()
            direct = git(staging, *fetch, *shallow, "--", url, commit, check=False)
            if direct.returncode:
                # Some servers only allow requests for advertised refs.
                git(staging, *fetch, "--", url, "+refs/heads/*:refs/heads/*", "+refs/tags/*:refs/tags/*")
            if git(staging, "cat-file", "-t", commit, check=False).stdout != b"commit\n":
                raise ValueError("pinned commit is missing")
            if depth == "full" and (staging / "shallow").exists():
                raise ValueError("upstream did not supply full history")
            staging.rename(repo)
    except ValueError as error:
        raise ValueError(f"{url} at {commit}: {error}") from error
    return repo


def shallow_objects(repo, commit):
    tree = git(repo, "rev-parse", f"{commit}^{{tree}}").stdout.strip()
    entries = git(repo, "ls-tree", "-rtz", commit).stdout.split(b"\0")
    objects = {commit.encode(), tree}
    for entry in filter(None, entries):
        mode, _, oid = entry.split(b"\t", 1)[0].split()
        if mode != b"160000":
            objects.add(oid)
    return objects


def write_pack(mirror, repos, objects):
    env = {**GIT_ENV, "GIT_ALTERNATE_OBJECT_DIRECTORIES": os.pathsep.join(
        str(repo.resolve() / "objects") for repo in repos
    )}
    # Sort the object IDs and choose deltas locally so upstream pack layout
    # cannot change the bytes stored in the fixed-output cache.
    with tempfile.TemporaryFile() as oids:
        oids.writelines(oid + b"\n" for oid in sorted(objects))
        oids.seek(0)
        with subprocess.Popen(
            ["git", "-C", mirror, "pack-objects", "--stdout", "--threads=1",
             "--no-reuse-object", "--no-reuse-delta"],
            stdin=oids, stdout=subprocess.PIPE, env=env,
        ) as pack:
            with pack.stdout:
                index = git(mirror, "index-pack", "--stdin", "--no-rev-index", stdin=pack.stdout, check=False)
            if pack.wait() or index.returncode:
                error = index.stderr.decode(errors="replace").strip()
                raise ValueError(f"Could not write Git cache for {mirror.name}: {error}")


def normalize(root, output):
    if not root.exists():
        return
    for group in sorted(root.iterdir()):
        repos = sorted(group.iterdir())
        full = set()
        shallow = {}
        commits = set()
        for repo in repos:
            commit, depth = repo.name.split("-")
            commits.add(commit)
            if depth == "full":
                full.update(git(repo, "rev-list", "--objects", "--no-object-names", commit).stdout.splitlines())
            else:
                shallow[commit] = shallow_objects(repo, commit)

        mirror = output / group.name
        init(mirror)
        objects = full.union(*shallow.values())
        write_pack(mirror, repos, objects)
        boundaries = sorted(commit for commit in shallow if commit.encode() not in full)
        if boundaries:
            (mirror / "shallow").write_text("".join(f"{commit}\n" for commit in boundaries), encoding="ascii")
        for commit in sorted(commits):
            git(mirror, "update-ref", f"refs/heads/pinned/{commit}", commit)


if __name__ == "__main__":
    try:
        command, root, *args = sys.argv[1:]
        if command == "acquire":
            print(acquire(Path(root), *args))
        elif command == "normalize":
            normalize(Path(root), Path(*args))
        else:
            raise ValueError(f"Unknown manifest Git command: {command}")
    except (OSError, ValueError) as error:
        sys.exit(str(error))
