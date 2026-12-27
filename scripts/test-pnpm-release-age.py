#!/usr/bin/env python3
"""Check that pnpm refuses young versions with the settings dotbot links into HOME.

Uses throwaway homes and a local registry. Tests the host's pnpm, or every path in PNPMS.
"""
import base64
import gzip
import hashlib
import http.server
import io
import json
import os
import re
import shutil
import subprocess
import tarfile
import tempfile
import threading
import time
import unittest
from pathlib import Path
from urllib.parse import unquote

REPO = Path(__file__).resolve().parent.parent
# Hours since release. pnpm 11 and later hold back one day by default, so 30 hours tests our own limit.
VERSIONS = {"1.0.0": 720, "1.0.1": 30, "1.0.2": 2}
EXCLUDED = re.findall(r"^min-release-age-exclude\[\]=(.+)$", (REPO / "npmrc").read_text(), re.MULTILINE)


def tarball(name, version):
    raw = io.BytesIO()
    manifest = json.dumps({"name": name, "version": version}).encode()
    with tarfile.open(fileobj=raw, mode="w") as archive:
        entry = tarfile.TarInfo("package/package.json")
        entry.size = len(manifest)
        archive.addfile(entry, io.BytesIO(manifest))
    return gzip.compress(raw.getvalue(), mtime=0)


class Registry(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        name, _, version = unquote(self.path).strip("/").partition("/-/")
        body = tarball(name, version) if version else json.dumps(self.metadata(name)).encode()
        self.send_response(200)
        self.send_header("content-type", "application/octet-stream" if version else "application/json")
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def metadata(self, name):
        released = {version: time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() - hours * 3600))
                    for version, hours in VERSIONS.items()}
        return {
            "name": name,
            "dist-tags": {"latest": "1.0.2"},
            "time": {"created": released["1.0.0"], "modified": released["1.0.2"], **released},
            "versions": {version: {"name": name, "version": version, "dist": {
                "tarball": f"http://127.0.0.1:{self.server.server_port}/{name}/-/{version}",
                "integrity": "sha512-" + base64.b64encode(hashlib.sha512(tarball(name, version)).digest()).decode(),
            }} for version in VERSIONS},
        }


class PnpmReleaseAge(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.registry = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Registry)
        cls.addClassCleanup(cls.registry.server_close)
        cls.addClassCleanup(cls.registry.shutdown)
        threading.Thread(target=cls.registry.serve_forever, daemon=True).start()
        linked = tempfile.TemporaryDirectory()
        cls.addClassCleanup(linked.cleanup)
        cls.linked = linked.name
        subprocess.run([REPO / "dotbot/bin/dotbot", "-d", REPO, "-c", REPO / "default.conf.yaml", "--only", "link"],
                       env={**os.environ, "HOME": cls.linked}, check=True, stdout=subprocess.DEVNULL)

    def check(self, names, spec, expected):
        """Run `pnpm add` in a fresh copy of the linked home and compare the installed versions."""
        for pnpm in os.environ.get("PNPMS", "pnpm").split():
            with self.subTest(pnpm=pnpm), tempfile.TemporaryDirectory() as root:
                home, project = Path(root, "home"), Path(root, "project")
                shutil.copytree(self.linked, home, symlinks=True)
                project.mkdir()
                (project / "package.json").write_text('{"name": "project", "private": true}')
                specs = [f"{name}@{spec}" for name in names]
                run = subprocess.run(
                    [pnpm, "add", *specs, f"--registry=http://127.0.0.1:{self.registry.server_port}/"],
                    cwd=project, env={"HOME": str(home), "PATH": os.environ["PATH"], "CI": "1"},
                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=False,
                )
                manifests = {name: project / "node_modules" / name / "package.json" for name in names}
                installed = {name: json.loads(path.read_text())["version"] if path.exists() else None
                             for name, path in manifests.items()}
                self.assertEqual(installed, dict.fromkeys(names, expected), f"{pnpm} add {' '.join(specs)}\n{run.stdout}")

    def test_a_range_skips_young_versions(self):
        self.check(["lab-package"], "^1.0.0", "1.0.0")

    def test_an_exact_version_30_hours_old_is_refused(self):
        self.check(["lab-package"], "1.0.1", None)

    def test_an_exact_version_two_hours_old_is_refused(self):
        self.check(["lab-package"], "1.0.2", None)

    def test_packages_excluded_in_npmrc_install_at_once(self):
        self.assertTrue(EXCLUDED)
        self.check([pattern.replace("*", "x") for pattern in EXCLUDED], "1.0.2", "1.0.2")

    def test_both_files_exclude_the_same_packages_as_npmrc(self):
        rc = re.findall(r"^minimum-release-age-exclude\[\]=(.+)$", (REPO / "config/pnpm/rc").read_text(), re.MULTILINE)
        yaml = re.findall(r'^  - "(.+)"$', (REPO / "config/pnpm/config.yaml").read_text(), re.MULTILINE)
        self.assertEqual(rc, EXCLUDED)
        self.assertEqual(yaml, EXCLUDED)


if __name__ == "__main__":
    unittest.main()
