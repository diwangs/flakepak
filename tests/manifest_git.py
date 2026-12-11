"""Exercise the patched builder against a local HTTPS Git remote."""

import http.server
import json
import os
import shutil
import ssl
import subprocess
import threading
from pathlib import Path
from urllib.parse import urlsplit


def run(*args, cwd=None, check=False):
    return subprocess.run(args, cwd=cwd, check=check, text=True, capture_output=True)


def git(repo, *args):
    return run("git", *args, cwd=repo, check=True).stdout.strip()


def commit(repo, text, links=()):
    (repo / "source.txt").write_text(text)
    git(repo, "add", "source.txt")
    if links:
        (repo / ".gitmodules").write_text("".join(
            f'[submodule "{path}"]\n\tpath = {path}\n\turl = {url}\n' for path, url, _ in links
        ))
        git(repo, "add", ".gitmodules")
        for path, _, oid in links:
            git(repo, "update-index", "--add", "--cacheinfo", f"160000,{oid},{path}")
    git(repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org", "commit", "-qm", text)
    return git(repo, "rev-parse", "HEAD")


class GitHandler(http.server.BaseHTTPRequestHandler):
    def serve_git(self):
        request = urlsplit(self.path)
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        env = {
            **os.environ,
            "GIT_PROJECT_ROOT": str(Path("remotes").resolve()),
            "GIT_HTTP_EXPORT_ALL": "1",
            "PATH_INFO": request.path,
            "QUERY_STRING": request.query,
            "REQUEST_METHOD": self.command,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "CONTENT_LENGTH": str(len(body)),
        }
        result = subprocess.run(["git", "http-backend"], input=body, capture_output=True, check=True, env=env)
        header, response = result.stdout.split(b"\r\n\r\n", 1)
        fields = dict(line.decode().split(": ", 1) for line in header.split(b"\r\n"))
        self.send_response(int(fields.pop("Status", "200").split()[0]))
        for field, value in fields.items():
            self.send_header(field, value)
        self.send_header("Content-Length", str(len(response)))
        self.end_headers()
        self.wfile.write(response)

    do_GET = do_POST = serve_git


def build(stage, state, out):
    return run(
        "flatpak-builder", "--user", "--arch=x86_64", "--disable-rofiles-fuse", f"--state-dir={state}",
        *stage, out, "manifest.json", check=False,
    )


def require(result):
    assert result.returncode == 0, result.stdout + result.stderr


def main():
    remotes = Path("remotes")
    remotes.mkdir()
    leaf, middle, parent = (remotes / f"{name}.git" for name in ("leaf", "middle", "parent"))
    for repo in (leaf, middle, parent):
        repo.mkdir()
        git(repo, "init", "-q", "--initial-branch=main")
    commit(leaf, "initial")
    leaf_a = commit(leaf, "first")
    leaf_b = commit(leaf, "second")
    middle_id = commit(middle, "middle", [("nested", "../leaf.git", leaf_a)])
    parent_id = commit(parent, "parent", [("child", "../middle.git", middle_id)])
    http_error_id = commit(parent, "bad", [("child", "http://127.0.0.1/never.git", middle_id)])
    result = run(
        "openssl", "req", "-x509", "-newkey", "rsa:2048", "-noenc", "-days", "1",
        "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
        "-out", "certificate.pem", "-keyout", "key.pem",
    )
    require(result)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("certificate.pem", "key.pem")
    os.environ["GIT_SSL_CAINFO"] = str(Path("certificate.pem").resolve())

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), GitHandler) as server:
        server.socket = context.wrap_socket(server.socket, server_side=True)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            base = f"https://127.0.0.1:{server.server_port}"
            manifest = {
                "id": "org.example.ManifestGit", "runtime": "org.example.Platform",
                "sdk": "org.example.Platform", "runtime-version": "stable",
                "modules": [
                    {"name": "parent", "buildsystem": "simple", "build-commands": [],
                     "sources": [{"type": "git", "url": base + "/parent.git", "commit": parent_id,
                                  "tag": "unused", "disable-shallow-clone": True}]},
                    {"name": "another", "buildsystem": "simple", "build-commands": [],
                     "sources": [{"type": "git", "url": base + "/leaf.git", "commit": leaf_b}]},
                ],
            }
            recipe = Path("manifest.json")
            recipe.write_text(json.dumps(manifest))
            stage = ["--download-only", "--allow-missing-runtimes"]
            require(build(stage, "raw-1", "build-1"))
            require(run(os.environ["FLAKEPAK_PINNED_GIT"], "normalize", "raw-1/pinned-git", "cache-1/git"))

            git(leaf, "switch", "-qc", "unrelated")
            unrelated = commit(leaf, "unrelated")
            git(leaf, "tag", "unrelated-tag")
            git(leaf, "repack", "-ad")
            require(build(stage, "raw-2", "build-2"))
            require(run(os.environ["FLAKEPAK_PINNED_GIT"], "normalize", "raw-2/pinned-git", "cache-2/git"))
            nix = [os.environ["FLAKEPAK_TEST_NIX"], "--extra-experimental-features", "nix-command"]
            first = run(*nix, "hash", "path", "cache-1")
            second = run(*nix, "hash", "path", "cache-2")
            require(first)
            require(second)
            assert first.stdout == second.stdout, (first.stdout, second.stdout)
            leaf_mirror = next(mirror for mirror in Path("cache-1/git").iterdir()
                               if run("git", "-C", mirror, "cat-file", "-e", leaf_b, check=False).returncode == 0)
            assert git(leaf_mirror, "rev-list", "--count", leaf_a) == "2"
            assert git(leaf_mirror, "rev-list", "--count", leaf_b) == "1"
            assert run("git", "-C", leaf_mirror, "cat-file", "-e", unrelated, check=False).returncode != 0

            root_source = manifest["modules"][0]["sources"][0]
            root_source["commit"] = http_error_id
            recipe.write_text(json.dumps(manifest))
            result = build(stage, "raw-insecure", "build-insecure")
            assert result.returncode and "requires HTTPS" in result.stderr and "child" in result.stderr, result.stderr
            root_source["commit"] = "0" * 40
            recipe.write_text(json.dumps(manifest))
            result = build(stage, "raw-missing", "build-missing")
            assert result.returncode and "pinned commit is missing" in result.stderr, result.stderr
            root_source["commit"] = parent_id
            recipe.write_text(json.dumps(manifest))
        finally:
            server.shutdown()
            worker.join()

    os.environ["FLAKEPAK_GIT_OFFLINE"] = "1"
    shutil.copytree("cache-1", "offline")
    offline = ["--disable-download", "--build-only", "--keep-build-dirs", "--sandbox"]
    require(build(offline, "offline", "build-offline"))
    nested = next(Path("offline/build").rglob("child/nested/source.txt"))
    assert nested.read_text() == "first"
    assert git(nested.parent, "rev-parse", "HEAD") == leaf_a
    assert git(nested.parent.parent, "rev-parse", "HEAD") == middle_id
    other = next(path for path in Path("offline/build").rglob("source.txt") if path.read_text() == "second")
    assert git(other.parent, "rev-parse", "HEAD") == leaf_b

    shutil.copytree("cache-1", "incomplete")
    shutil.rmtree(Path("incomplete/git") / leaf_mirror.name)
    result = build(offline, "incomplete", "build-incomplete")
    assert result.returncode and "Missing offline Git submodule nested" in result.stderr, result.stderr


if __name__ == "__main__":
    main()
