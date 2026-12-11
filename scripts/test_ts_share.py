#!/usr/bin/env python3
"""Unit tests for scripts/ts-share (stdlib-only, Python 3.9+ compatible)."""

from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import socket
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPT_PATH = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "ts-share"
)


def load_module():
    loader = importlib.machinery.SourceFileLoader("ts_share_mod", SCRIPT_PATH)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[loader.name] = mod
    loader.exec_module(mod)
    return mod


ts = load_module()


class FakeReloadResponder:
    """Simulates ts-proxy-caddy-reload.service watching .reload-trigger."""

    def __init__(self, dev_dir: Path, fail_with: str | None = None) -> None:
        self.dev_dir = dev_dir
        self.trigger = dev_dir / ".reload-trigger"
        self.status = dev_dir / ".reload-status"
        self.fail_with = fail_with
        self.reloads = 0
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._loop, daemon=True)

    def start(self) -> "FakeReloadResponder":
        self._thread.start()
        return self

    def stop(self) -> None:
        self._stop.set()
        self._thread.join(timeout=2.0)

    def _loop(self) -> None:
        last_nonce = ""
        while not self._stop.is_set():
            try:
                nonce = self.trigger.read_text(encoding="utf-8").strip()
            except OSError:
                nonce = ""
            if nonce and nonce != last_nonce:
                last_nonce = nonce
                self.reloads += 1
                result = f"err:{self.fail_with}" if self.fail_with else "ok"
                self.status.write_text(f"{nonce} {result}\n", encoding="utf-8")
            time.sleep(0.01)


def make_local_cfg(
    dev_dir: Path,
    state_dir: Path,
    domain: str = "dev.bagerbach.com",
    domain_explicit: bool = False,
) -> ts.Config:
    return ts.Config(
        domain=domain,
        domain_explicit=domain_explicit,
        proxy_host="agents-fsn1",
        mode="local",
        dev_dir=dev_dir,
        state_dir=state_dir,
        reload_timeout_s=2.0,
    )


def make_remote_cfg(
    state_dir: Path,
    proxy_host: str = "agents-fsn1",
    domain: str = "dev.bagerbach.com",
    domain_explicit: bool = False,
    remote_bin: str = "",
) -> ts.Config:
    return ts.Config(
        domain=domain,
        domain_explicit=domain_explicit,
        proxy_host=proxy_host,
        mode="remote",
        dev_dir=Path("/nonexistent/ts-proxy/dev"),
        state_dir=state_dir,
        reload_timeout_s=2.0,
        remote_bin=remote_bin,
    )


def run_capturing(fn, *args, **kwargs):
    out = io.StringIO()
    err = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        fn(*args, **kwargs)
    return out.getvalue(), err.getvalue()


class TestValidationAndParsing(unittest.TestCase):
    def test_validate_slug(self):
        self.assertEqual(ts.validate_slug("a"), "a")
        self.assertEqual(ts.validate_slug("my-app-1"), "my-app-1")
        self.assertEqual(ts.validate_slug("a" * 63), "a" * 63)

        for bad in ("", "MyApp", "-bad", "bad-", "a" * 64, "list", "stop", "gc", "renew", "help", "_stage", "a_b"):
            with self.subTest(bad=bad):
                with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                    ts.validate_slug(bad)

    def test_validate_domain_and_proxy_host(self):
        self.assertEqual(ts.validate_domain("Dev.Bagerbach.Com."), "dev.bagerbach.com")
        for bad in ("", "localhost", "bad domain.com", "a.{b}.com"):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.validate_domain(bad)

        self.assertEqual(ts.validate_proxy_host("agents-fsn1"), "agents-fsn1")
        self.assertEqual(ts.validate_proxy_host("user@host.ts.net"), "user@host.ts.net")
        for bad in ("", "-oProxyCommand=bad", "host with space", "host;id"):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.validate_proxy_host(bad)

    def test_parse_ttl(self):
        self.assertEqual(ts.parse_ttl("30m"), (1800, "30m"))
        self.assertEqual(ts.parse_ttl("2h"), (7200, "2h"))
        self.assertEqual(ts.parse_ttl("7d"), (7 * 86400, "7d"))
        self.assertEqual(ts.parse_ttl("45s"), (45, "45s"))
        for never_val in ("never", "0", "none", "inf"):
            self.assertEqual(ts.parse_ttl(never_val), (None, "never"))
        for bad in ("0h", "-5m", "2w", "abc"):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.parse_ttl(bad)

    def test_classify_network_target(self):
        port_res = ts.classify_network_target("3000")
        assert port_res is not None
        self.assertEqual(port_res["upstream"], "http://127.0.0.1:3000")
        self.assertFalse(port_res["explicit_host"])

        url_res = ts.classify_network_target("https://janus.tail.ts.net:8443")
        assert url_res is not None
        self.assertEqual(url_res["scheme"], "https")
        self.assertEqual(url_res["host"], "janus.tail.ts.net")
        self.assertEqual(url_res["port"], 8443)
        self.assertTrue(url_res["explicit_host"])

        v6_res = ts.classify_network_target("[::1]:5173")
        assert v6_res is not None
        self.assertEqual(v6_res["host"], "::1")
        self.assertEqual(v6_res["port"], 5173)
        self.assertEqual(v6_res["upstream"], "http://[::1]:5173")

        self.assertIsNone(ts.classify_network_target("./dist"))
        self.assertIsNone(ts.classify_network_target("/tmp/report.html"))

        for bad in (
            "0",
            "70000",
            "http://127.0.0.1:0",
            "http://user:pass@127.0.0.1:3000",
            "http://127.0.0.1:3000/sub",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                    ts.classify_network_target(bad)

    def test_mode_autodetect_and_flags(self):
        with tempfile.TemporaryDirectory() as tmp:
            existing_dev = Path(tmp) / "dev"
            existing_dev.mkdir()
            missing_dev = Path(tmp) / "missing"

            with mock.patch.dict(os.environ, {"TS_SHARE_DIR": str(existing_dev)}, clear=False):
                os.environ.pop("TS_SHARE_MODE", None)
                cfg, rest, show_help = ts.parse_global_args(["list"])
                self.assertEqual(cfg.mode, "local")
                self.assertEqual(rest, ["list"])
                self.assertFalse(show_help)

                cfg_r, _, _ = ts.parse_global_args(["--remote", "list"])
                self.assertEqual(cfg_r.mode, "remote")

                cfg_p, _, _ = ts.parse_global_args(["--proxy-host", "my-proxy", "list"])
                self.assertEqual(cfg_p.mode, "remote")
                self.assertEqual(cfg_p.proxy_host, "my-proxy")

            with mock.patch.dict(os.environ, {"TS_SHARE_DIR": str(missing_dev)}, clear=False):
                os.environ.pop("TS_SHARE_MODE", None)
                cfg, _, _ = ts.parse_global_args(["list"])
                self.assertEqual(cfg.mode, "remote")

                cfg_l, _, _ = ts.parse_global_args(["--local", "list"])
                self.assertEqual(cfg_l.mode, "local")

            # Option value "--help" after --display does not trigger global help
            with mock.patch.dict(os.environ, {"TS_SHARE_DIR": str(existing_dev)}, clear=False):
                _, rest, show_help = ts.parse_global_args(["app", "3000", "--display", "--help"])
                self.assertFalse(show_help)
                self.assertEqual(rest, ["app", "3000", "--display", "--help"])

            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.parse_global_args(["--local", "--remote", "list"])


class TestLocalMode(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.base = Path(self.tmp.name)
        os.chmod(self.base, 0o755)
        self.dev_dir = self.base / "dev"
        self.dev_dir.mkdir(mode=0o755)
        os.chmod(self.dev_dir, 0o755)
        self.state_dir = self.base / "state"
        self.cfg = make_local_cfg(self.dev_dir, self.state_dir)
        self.reloader = FakeReloadResponder(self.dev_dir).start()
        self._env_patch = mock.patch.dict(
            os.environ, {"TS_SHARE_ALLOWED_ROOTS": str(self.base)}, clear=False
        )
        self._env_patch.start()

    def tearDown(self):
        self._env_patch.stop()
        self.reloader.stop()
        self.tmp.cleanup()

    def test_share_port_list_renew_stop(self):
        out, _ = run_capturing(ts.local_cmd_share, self.cfg, ["my-app", "3000", "--ttl", "2h"])
        self.assertIn("https://my-app.dev.bagerbach.com -> http://127.0.0.1:3000 (proxy, ttl 2h)", out)

        routes = self.cfg.routes_file.read_text(encoding="utf-8")
        self.assertIn("@share_my_app host my-app.dev.bagerbach.com", routes)
        self.assertIn("\treverse_proxy http://127.0.0.1:3000", routes)

        list_out, _ = run_capturing(ts.local_cmd_list, self.cfg, True)
        rows = json.loads(list_out)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["slug"], "my-app")
        self.assertEqual(rows[0]["kind"], "proxy")

        reloads_before = self.reloader.reloads
        renew_out, _ = run_capturing(ts.local_cmd_renew, self.cfg, ["my-app", "--ttl", "never"])
        self.assertIn("no expiry", renew_out)
        self.assertEqual(self.reloader.reloads, reloads_before)

        stop_out, _ = run_capturing(ts.local_cmd_stop, self.cfg, ["my-app"])
        self.assertIn("Stopped https://my-app.dev.bagerbach.com", stop_out)
        self.assertEqual(ts.load_state(self.cfg)["shares"], {})

    def test_share_dir_and_file_and_permissions(self):
        site_dir = self.base / "site"
        site_dir.mkdir(mode=0o755)
        os.chmod(site_dir, 0o755)
        index = site_dir / "index.html"
        index.write_text("<h1>hi</h1>", encoding="utf-8")
        os.chmod(index, 0o644)

        run_capturing(ts.local_cmd_share, self.cfg, ["docs", str(site_dir)])
        run_capturing(ts.local_cmd_share, self.cfg, ["report", str(index)])

        routes = self.cfg.routes_file.read_text(encoding="utf-8")
        self.assertIn("\tfile_server browse", routes)
        self.assertIn('rewrite * "/index.html"', routes)

        # Unreadable file rejected
        secret = self.base / "secret.txt"
        secret.write_text("nope", encoding="utf-8")
        os.chmod(secret, 0o600)
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            ts.local_cmd_share(self.cfg, ["sec", str(secret)])

        # Path traversal rejected in local mode
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            ts.local_cmd_share(self.cfg, ["trav", "../etc/passwd"])

    def test_reload_failure_rolls_back_state(self):
        # First-ever share failure rolls back to empty routes/state
        self.reloader.fail_with = "initial error"
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            ts.local_cmd_share(self.cfg, ["first-bad", "3000"])
        self.assertEqual(ts.load_state(self.cfg)["shares"], {})
        self.assertNotIn("first-bad", self.cfg.routes_file.read_text(encoding="utf-8"))
        self.reloader.fail_with = None

        run_capturing(ts.local_cmd_share, self.cfg, ["good", "3000"])
        good_routes = self.cfg.routes_file.read_text(encoding="utf-8")
        good_state = self.cfg.state_file.read_text(encoding="utf-8")

        self.reloader.fail_with = "syntax error"
        with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
            ts.local_cmd_share(self.cfg, ["bad", "4000"])

        self.assertEqual(self.cfg.routes_file.read_text(encoding="utf-8"), good_routes)
        self.assertEqual(self.cfg.state_file.read_text(encoding="utf-8"), good_state)

    def test_stage_file_dir_replace_stop_and_gc(self):
        # 1. Stage a single file (including leading dot in filename)
        src_file = self.base / ".report.html"
        src_file.write_text("<html>v1</html>", encoding="utf-8")
        os.chmod(src_file, 0o600)  # Even 0600 on client must become 0644 on proxy!

        buf = io.BytesIO()
        ts.pack_path_to_tar_stream(src_file, "file", buf)
        buf.seek(0)

        with mock.patch.object(sys, "stdin", mock.Mock(buffer=buf)):
            out, _ = run_capturing(
                ts.local_cmd_stage,
                self.cfg,
                [
                    "rep",
                    "--kind",
                    "file",
                    "--filename",
                    ".report.html",
                    "--ttl",
                    "1h",
                    "--display",
                    "mac:.report.html (staged)",
                    "--source",
                    "mac",
                ],
            )
        self.assertIn("https://rep.dev.bagerbach.com -> mac:.report.html (staged) (file, ttl 1h)", out)
        staged_file = self.cfg.staged_dir / "rep" / ".report.html"
        self.assertTrue(staged_file.is_file())
        self.assertEqual(staged_file.read_text(encoding="utf-8"), "<html>v1</html>")
        self.assertEqual(stat.S_IMODE(staged_file.stat().st_mode), 0o644)

        # 2. Overwrite same slug with a staged directory (old .report.html must disappear!)
        src_dir = self.base / "dist"
        (src_dir / ".well-known").mkdir(parents=True)
        (src_dir / ".well-known" / "info.txt").write_text("ok", encoding="utf-8")
        (src_dir / "page-{1}.html").write_text("curly", encoding="utf-8")

        buf2 = io.BytesIO()
        ts.pack_path_to_tar_stream(src_dir, "dir", buf2)
        buf2.seek(0)
        with mock.patch.object(sys, "stdin", mock.Mock(buffer=buf2)):
            run_capturing(
                ts.local_cmd_stage,
                self.cfg,
                ["rep", "--kind", "dir", "--ttl", "1h", "--display", "mac:dist/ (staged)"],
            )
        self.assertFalse((self.cfg.staged_dir / "rep" / ".report.html").exists())
        self.assertEqual(
            (self.cfg.staged_dir / "rep" / ".well-known" / "info.txt").read_text(encoding="utf-8"),
            "ok",
        )
        self.assertEqual(
            (self.cfg.staged_dir / "rep" / "page-{1}.html").read_text(encoding="utf-8"),
            "curly",
        )

        # 3. Reload failure during re-stage rolls back staged dir intact!
        src_dir2 = self.base / "dist2"
        src_dir2.mkdir()
        (src_dir2 / "broken.html").write_text("broken", encoding="utf-8")
        buf3 = io.BytesIO()
        ts.pack_path_to_tar_stream(src_dir2, "dir", buf3)
        buf3.seek(0)
        self.reloader.fail_with = "boom"
        with mock.patch.object(sys, "stdin", mock.Mock(buffer=buf3)):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.local_cmd_stage(self.cfg, ["rep", "--kind", "dir", "--ttl", "1h"])
        self.reloader.fail_with = None
        self.assertTrue((self.cfg.staged_dir / "rep" / "page-{1}.html").is_file())
        self.assertFalse((self.cfg.staged_dir / "rep" / "broken.html").exists())

        # 4. Overwriting staged share with a port cleans up staged/rep
        run_capturing(ts.local_cmd_share, self.cfg, ["rep", "4000"])
        self.assertFalse((self.cfg.staged_dir / "rep").exists())

    def test_gc_cleans_expired_and_old_orphans_but_keeps_fresh_uploads(self):
        # Stage a share that is already expired
        src = self.base / "old.html"
        src.write_text("old", encoding="utf-8")
        buf = io.BytesIO()
        ts.pack_path_to_tar_stream(src, "file", buf)
        buf.seek(0)
        with mock.patch.object(sys, "stdin", mock.Mock(buffer=buf)):
            run_capturing(ts.local_cmd_stage, self.cfg, ["exp", "--kind", "file", "--filename", "old.html", "--ttl", "1h"])

        # Backdate expires_at so it's expired
        st = ts.load_state(self.cfg)
        st["shares"]["exp"]["expires_at"] = time.time() - 10
        self.cfg.state_file.write_text(json.dumps(st), encoding="utf-8")

        # Create one stale orphan (> 1h old) and one fresh in-flight upload (< 1h old)
        stale_orphan = self.cfg.staged_dir / "abandoned"
        stale_orphan.mkdir(parents=True, exist_ok=True)
        old_ts = time.time() - (ts.ORPHAN_STAGED_AGE_S + 120)
        os.utime(stale_orphan, (old_ts, old_ts))

        fresh_upload = self.cfg.staged_dir / ".upload-inflight-123"
        fresh_upload.mkdir(parents=True, exist_ok=True)

        out, _ = run_capturing(ts.local_cmd_gc, self.cfg)
        self.assertIn("Removed 1 expired share(s): exp", out)
        self.assertIn("Pruned 1 stale staged dir(s): abandoned", out)
        self.assertFalse((self.cfg.staged_dir / "exp").exists())
        self.assertFalse(stale_orphan.exists())
        self.assertTrue(fresh_upload.exists())

    def test_extract_tar_safely_rejects_malicious_entries(self):
        def make_tar_bytes(add_fn) -> io.BytesIO:
            buf = io.BytesIO()
            with tarfile.open(fileobj=buf, mode="w|gz") as tar:
                add_fn(tar)
            buf.seek(0)
            return buf

        cases = [
            # Absolute path
            lambda t: t.addfile(tarfile.TarInfo("/etc/passwd"), io.BytesIO(b"x")),
            # Parent traversal
            lambda t: t.addfile(tarfile.TarInfo("../escape.txt"), io.BytesIO(b"x")),
            # Symlink
            lambda t: _add_symlink(t, "link", "/etc/passwd"),
        ]
        for idx, builder in enumerate(cases):
            with self.subTest(case=idx):
                dest = self.base / f"extract_{idx}"
                dest.mkdir()
                stream = make_tar_bytes(builder)
                with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                    ts.extract_tar_safely(stream, dest)


def _add_symlink(tar: tarfile.TarFile, name: str, linkname: str) -> None:
    info = tarfile.TarInfo(name)
    info.type = tarfile.SYMTYPE
    info.linkname = linkname
    tar.addfile(info)


class TestRemoteMode(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.base = Path(self.tmp.name)
        os.chmod(self.base, 0o755)
        self.state_dir = self.base / "client_state"
        self.sock_dir = self.base / "socks"
        self.sock_dir.mkdir(mode=0o700)
        self.cfg = make_remote_cfg(self.state_dir)
        self._env_patch = mock.patch.dict(
            os.environ, {"TS_SHARE_SOCKET_DIR": str(self.sock_dir)}, clear=False
        )
        self._env_patch.start()

    def tearDown(self):
        self._env_patch.stop()
        self.tmp.cleanup()

    def test_build_remote_shell_cmd(self):
        sh = ts.build_remote_shell_cmd(self.cfg, ["list", "--json"])
        self.assertIn('$HOME/.local/bin/ts-share', sh)
        self.assertIn("--local list --json", sh)

        cfg_custom = make_remote_cfg(
            self.state_dir,
            domain="custom.example.com",
            domain_explicit=True,
            remote_bin="/opt/bin/ts-share",
        )
        sh2 = ts.build_remote_shell_cmd(cfg_custom, ["stop", "my-app"])
        self.assertEqual(
            sh2,
            "exec /opt/bin/ts-share --local --domain custom.example.com stop my-app",
        )

    def test_remote_port_tunnel_lifecycle_and_reshare(self):
        ssh_calls: list[list[str]] = []
        allocated_ports = iter(["41111", "42222"])
        active_socks: set[str] = set()

        def fake_run_subprocess(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            ssh_calls.append(cmd)
            if "-M" in cmd:
                sock = cmd[cmd.index("-S") + 1]
                Path(sock).write_text("sock", encoding="utf-8")
                active_socks.add(sock)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                sock = cmd[cmd.index("-S") + 1]
                if op == "forward":
                    return subprocess.CompletedProcess(cmd, 0, next(allocated_ports) + "\n", "")
                if op == "check":
                    if sock in active_socks:
                        return subprocess.CompletedProcess(cmd, 0, "", "Master running (pid=9999)\n")
                    return subprocess.CompletedProcess(cmd, 255, "", "Control socket connect: No such file")
                if op == "exit":
                    active_socks.discard(sock)
                    if Path(sock).exists():
                        Path(sock).unlink()
                    return subprocess.CompletedProcess(cmd, 0, "", "Exit request sent.\n")
            # Remote ts-share registration
            remote_cmd = cmd[-1]
            if "41111" in remote_cmd:
                return subprocess.CompletedProcess(
                    cmd, 0, "https://app.dev.bagerbach.com -> host:127.0.0.1:3000 (tunnel :41111) (proxy, ttl 24h)\n", ""
                )
            if "42222" in remote_cmd:
                return subprocess.CompletedProcess(
                    cmd, 0, "https://app.dev.bagerbach.com -> host:127.0.0.1:4000 (tunnel :42222) (proxy, ttl 2h)\n", ""
                )
            if "stop app" in remote_cmd:
                return subprocess.CompletedProcess(cmd, 0, "Stopped https://app.dev.bagerbach.com\n", "")
            return subprocess.CompletedProcess(cmd, 0, "", "")

        with mock.patch.object(ts, "run_subprocess", side_effect=fake_run_subprocess), \
             mock.patch.object(ts, "tcp_reachable", return_value=False):
            # 1. Share port 3000
            out1, _ = run_capturing(ts.remote_cmd_share, self.cfg, ["app", "3000"])
            self.assertIn("https://app.dev.bagerbach.com", out1)
            rec1 = ts.load_tunnel_record(self.cfg, "agents-fsn1", "app")
            assert rec1 is not None
            self.assertEqual(rec1["remote_port"], 41111)
            self.assertEqual(rec1["local_port"], 3000)
            self.assertEqual(rec1["pid"], 9999)
            sock1 = rec1["control_socket"]
            self.assertIn(sock1, active_socks)

            # 2. Re-share same slug on port 4000 -> old tunnel closed, new tunnel saved!
            run_capturing(ts.remote_cmd_share, self.cfg, ["app", "4000", "--ttl", "2h"])
            self.assertNotIn(sock1, active_socks)
            rec2 = ts.load_tunnel_record(self.cfg, "agents-fsn1", "app")
            assert rec2 is not None
            self.assertEqual(rec2["remote_port"], 42222)
            sock2 = rec2["control_socket"]
            self.assertIn(sock2, active_socks)

            # 3. Stop app -> tears down tunnel & deletes record
            stop_out, _ = run_capturing(ts.remote_cmd_stop, self.cfg, ["app"])
            self.assertIn("Stopped https://app.dev.bagerbach.com", stop_out)
            self.assertNotIn(sock2, active_socks)
            self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "app"))

    def test_remote_tunnel_torn_down_if_registration_fails(self):
        active_socks: set[str] = set()

        def fake_run_subprocess(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            if "-M" in cmd:
                sock = cmd[cmd.index("-S") + 1]
                Path(sock).write_text("sock", encoding="utf-8")
                active_socks.add(sock)
                return subprocess.CompletedProcess(cmd, 0, "", "")
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                sock = cmd[cmd.index("-S") + 1]
                if op == "forward":
                    return subprocess.CompletedProcess(cmd, 0, "45555\n", "")
                if op == "check":
                    return subprocess.CompletedProcess(cmd, 0 if sock in active_socks else 255, "", "pid=42\n")
                if op == "exit":
                    active_socks.discard(sock)
                    Path(sock).unlink(missing_ok=True)
                    return subprocess.CompletedProcess(cmd, 0, "", "")
            # Simulate Caddy reload failure on proxy host
            return subprocess.CompletedProcess(cmd, 1, "", "ts-share: caddy reload failed\n")

        with mock.patch.object(ts, "run_subprocess", side_effect=fake_run_subprocess), \
             mock.patch.object(ts, "tcp_reachable", return_value=False):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.remote_cmd_share(self.cfg, ["fail-app", "3000"])

        self.assertEqual(active_socks, set())
        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "fail-app"))

    def test_remote_ipv6_loopback_detection(self):
        # Simulate server listening only on ::1
        def fake_tcp(host: str, port: int, timeout: float = 0.25) -> bool:
            return host == "::1" and port == 5173

        with mock.patch.object(ts, "tcp_reachable", side_effect=fake_tcp):
            self.assertEqual(ts.resolve_local_loopback_host("127.0.0.1", 5173, False), "::1")
            self.assertEqual(ts.resolve_local_loopback_host("localhost", 5173, True), "::1")
            # Explicit 127.0.0.1 is respected verbatim
            self.assertEqual(ts.resolve_local_loopback_host("127.0.0.1", 5173, True), "127.0.0.1")

    def test_remote_direct_non_loopback_and_explicit_direct_flag(self):
        recorded_remote_args: list[list[str]] = []

        def fake_remote(cfg: ts.Config, args: list[str]) -> subprocess.CompletedProcess[str]:
            recorded_remote_args.append(args)
            return subprocess.CompletedProcess(["ssh"], 0, "ok\n", "")

        with mock.patch.object(ts, "run_remote_ts_share", side_effect=fake_remote), \
             mock.patch.object(ts, "start_tunnel", side_effect=AssertionError("should not tunnel")), \
             mock.patch.object(ts, "get_tailscale_ipv4", return_value="100.64.0.9"):
            # Explicit non-loopback host -> direct without tunnel
            run_capturing(ts.remote_cmd_share, self.cfg, ["status", "http://janus.tail.ts.net:3080"])
            self.assertEqual(recorded_remote_args[-1][0], "status")
            self.assertEqual(recorded_remote_args[-1][1], "http://janus.tail.ts.net:3080")

            # Local port with --direct -> uses tailscale IPv4
            run_capturing(ts.remote_cmd_share, self.cfg, ["api", "8080", "--direct"])
            self.assertEqual(recorded_remote_args[-1][0], "api")
            self.assertEqual(recorded_remote_args[-1][1], "http://100.64.0.9:8080")

    def test_remote_stop_when_remote_already_expired_cleans_local_tunnel(self):
        sock = self.sock_dir / "old.sock"
        sock.write_text("sock", encoding="utf-8")
        ts.save_tunnel_record(
            self.cfg,
            {
                "slug": "stale",
                "proxy_host": "agents-fsn1",
                "local_host": "127.0.0.1",
                "local_port": 3000,
                "remote_port": 44444,
                "control_socket": str(sock),
            },
        )

        def fake_run_subprocess(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                if op == "check":
                    return subprocess.CompletedProcess(cmd, 0, "", "Master running (pid=11)\n")
                if op == "exit":
                    sock.unlink(missing_ok=True)
                    return subprocess.CompletedProcess(cmd, 0, "", "")
            return subprocess.CompletedProcess(cmd, 1, "", "ts-share: share 'stale' not found\n")

        with mock.patch.object(ts, "run_subprocess", side_effect=fake_run_subprocess):
            out, _ = run_capturing(ts.remote_cmd_stop, self.cfg, ["stale"])
        self.assertIn("Closed local tunnel for stale", out)
        self.assertFalse(sock.exists())
        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "stale"))

    def test_remote_gc_prunes_dead_and_removed_local_tunnels(self):
        live_active_sock = self.sock_dir / "live_active.sock"
        live_gone_sock = self.sock_dir / "live_gone.sock"
        dead_sock = self.sock_dir / "dead.sock"
        for s in (live_active_sock, live_gone_sock, dead_sock):
            s.write_text("sock", encoding="utf-8")

        for slug, s in [("active", live_active_sock), ("gone", live_gone_sock), ("dead", dead_sock)]:
            ts.save_tunnel_record(
                self.cfg,
                {
                    "slug": slug,
                    "proxy_host": "agents-fsn1",
                    "local_host": "127.0.0.1",
                    "local_port": 3000,
                    "remote_port": 40000,
                    "control_socket": str(s),
                },
            )

        alive_set = {str(live_active_sock), str(live_gone_sock)}

        def fake_run_subprocess(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                sock = cmd[cmd.index("-S") + 1]
                if op == "check":
                    return subprocess.CompletedProcess(cmd, 0 if sock in alive_set else 255, "", "")
                if op == "exit":
                    alive_set.discard(sock)
                    Path(sock).unlink(missing_ok=True)
                    return subprocess.CompletedProcess(cmd, 0, "", "")
            remote_sh = cmd[-1]
            if "list --json" in remote_sh:
                payload = json.dumps([{"slug": "active"}, {"slug": "dead"}])
                return subprocess.CompletedProcess(cmd, 0, payload, "")
            return subprocess.CompletedProcess(cmd, 0, "", "")

        with mock.patch.object(ts, "run_subprocess", side_effect=fake_run_subprocess):
            out, _ = run_capturing(ts.remote_cmd_gc, self.cfg)

        self.assertIn("Cleaned 2 local tunnel(s): dead, gone", out)
        self.assertIsNotNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "active"))
        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "gone"))
        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "dead"))
        self.assertIn(str(live_active_sock), alive_set)

    def test_remote_file_and_dir_stage_end_to_end_via_local_process(self):
        """End-to-end test: remote pack -> pipe -> real local ts-share _stage -> Caddy routes."""
        proxy_dev = self.base / "proxy_dev"
        proxy_dev.mkdir(mode=0o755)
        reloader = FakeReloadResponder(proxy_dev).start()
        try:
            # Create a local dir with nested files, a symlink to a file, and a circular symlink
            site = self.base / "my_site"
            (site / "assets").mkdir(parents=True)
            (site / "index.html").write_text("<h1>Hello</h1>", encoding="utf-8")
            linked_target = self.base / "external.css"
            linked_target.write_text("body { color: black; }", encoding="utf-8")
            os.symlink(linked_target, site / "assets" / "app.css")
            os.symlink(site, site / "assets" / "loop")

            # Intercept build_ssh_cmd to invoke local SCRIPT_PATH directly with TS_SHARE_DIR=proxy_dev!
            def fake_build_ssh_cmd(cfg: ts.Config, remote_args: list[str]) -> list[str]:
                return [sys.executable, SCRIPT_PATH, "--local", *remote_args]

            with mock.patch.dict(os.environ, {"TS_SHARE_DIR": str(proxy_dev)}, clear=False), \
                 mock.patch.object(ts, "build_ssh_cmd", side_effect=fake_build_ssh_cmd):
                out, err = run_capturing(ts.remote_cmd_share, self.cfg, ["demo-site", str(site), "--ttl", "4h"])

            self.assertIn("https://demo-site.dev.bagerbach.com", out)
            self.assertIn("skipping symlink loop", err)
            staged_root = proxy_dev / "staged" / "demo-site"
            self.assertEqual((staged_root / "index.html").read_text(encoding="utf-8"), "<h1>Hello</h1>")
            self.assertEqual((staged_root / "assets" / "app.css").read_text(encoding="utf-8"), "body { color: black; }")
            self.assertFalse((staged_root / "assets" / "loop").exists())
            routes = (proxy_dev / "routes.caddy").read_text(encoding="utf-8")
            self.assertIn("@share_demo_site host demo-site.dev.bagerbach.com", routes)
            self.assertIn("\tfile_server browse", routes)
        finally:
            reloader.stop()

    def test_socket_path_stays_well_under_macos_sun_path_limit(self):
        long_slug = "a" * 63
        key = ts.hashlib.sha256(f"agents-fsn1\0{long_slug}".encode("utf-8")).hexdigest()[:16]
        sample = Path("/tmp") / f"ts-share-{os.getuid()}" / f"{key}-99999-999999.sock"
        self.assertLess(len(str(sample).encode("utf-8")), 100)

    def test_remote_force_tunnel_for_lan_target(self):
        started: list[tuple[str, str, str, int]] = []

        def fake_start(proxy_host: str, slug: str, local_host: str, local_port: int):
            started.append((proxy_host, slug, local_host, local_port))
            return {
                "slug": slug,
                "proxy_host": proxy_host,
                "local_host": local_host,
                "local_port": local_port,
                "remote_port": 46001,
                "control_socket": str(self.sock_dir / "lan.sock"),
                "pid": 123,
                "created_at": time.time(),
            }

        with mock.patch.object(ts, "start_tunnel", side_effect=fake_start), \
             mock.patch.object(
                 ts,
                 "run_remote_ts_share",
                 return_value=subprocess.CompletedProcess(["ssh"], 0, "ok\n", ""),
             ):
            run_capturing(ts.remote_cmd_share, self.cfg, ["lan", "http://192.168.1.50:8080", "--tunnel"])

        self.assertEqual(started, [("agents-fsn1", "lan", "192.168.1.50", 8080)])

    def test_remote_stage_replaces_old_tunnel_and_stop_error_preserves_tunnel(self):
        sock = self.sock_dir / "existing.sock"
        sock.write_text("sock", encoding="utf-8")
        ts.save_tunnel_record(
            self.cfg,
            {
                "slug": "swap",
                "proxy_host": "agents-fsn1",
                "local_host": "127.0.0.1",
                "local_port": 3000,
                "remote_port": 47000,
                "control_socket": str(sock),
            },
        )

        # Transient SSH error during stop must NOT discard local tunnel tracking
        with mock.patch.object(
            ts,
            "run_remote_ts_share",
            return_value=subprocess.CompletedProcess(["ssh"], 255, "", "ssh: Connection timed out\n"),
        ):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                ts.remote_cmd_stop(self.cfg, ["swap"])
        self.assertIsNotNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "swap"))
        self.assertTrue(sock.exists())

        # Replacing slug 'swap' with a staged file stops and deletes the old tunnel
        f = self.base / "note.txt"
        f.write_text("hello", encoding="utf-8")

        def fake_ssh_check_exit(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                if op == "check":
                    return subprocess.CompletedProcess(cmd, 0, "", "pid=7\n")
                if op == "exit":
                    sock.unlink(missing_ok=True)
                    return subprocess.CompletedProcess(cmd, 0, "", "")
            return subprocess.CompletedProcess(cmd, 0, "", "")

        with mock.patch.object(ts, "remote_stage_path", return_value=None), \
             mock.patch.object(ts, "run_subprocess", side_effect=fake_ssh_check_exit):
            run_capturing(ts.remote_cmd_share, self.cfg, ["swap", str(f)])

        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "swap"))
        self.assertFalse(sock.exists())

    def test_remote_stop_all_and_renew_and_list(self):
        s1 = self.sock_dir / "t1.sock"
        s2 = self.sock_dir / "t2.sock"
        s1.write_text("sock", encoding="utf-8")
        s2.write_text("sock", encoding="utf-8")
        ts.save_tunnel_record(
            self.cfg,
            {"slug": "a", "proxy_host": "agents-fsn1", "control_socket": str(s1)},
        )
        ts.save_tunnel_record(
            self.cfg,
            {"slug": "b", "proxy_host": "other-proxy", "control_socket": str(s2)},
        )

        def fake_subproc(cmd: list[str]) -> subprocess.CompletedProcess[str]:
            if "-O" in cmd:
                op = cmd[cmd.index("-O") + 1]
                sock = cmd[cmd.index("-S") + 1]
                if op == "check":
                    return subprocess.CompletedProcess(cmd, 0, "", "pid=5\n")
                if op == "exit":
                    Path(sock).unlink(missing_ok=True)
                    return subprocess.CompletedProcess(cmd, 0, "", "")
            remote = cmd[-1]
            if "stop --all" in remote:
                return subprocess.CompletedProcess(cmd, 0, "Stopped 1 share(s).\n", "")
            if "renew a --ttl 7d" in remote:
                return subprocess.CompletedProcess(cmd, 0, "Renewed https://a.dev.bagerbach.com (ttl 7d)\n", "")
            if "list --json" in remote:
                return subprocess.CompletedProcess(cmd, 0, "[]\n", "")
            return subprocess.CompletedProcess(cmd, 0, "", "")

        with mock.patch.object(ts, "run_subprocess", side_effect=fake_subproc):
            out_l, _ = run_capturing(ts.remote_cmd_list, self.cfg, True)
            self.assertEqual(out_l.strip(), "[]")
            out_r, _ = run_capturing(ts.remote_cmd_renew, self.cfg, ["a", "--ttl", "7d"])
            self.assertIn("Renewed", out_r)
            out_s, _ = run_capturing(ts.remote_cmd_stop, self.cfg, ["--all"])
            self.assertIn("Stopped 1 share(s).", out_s)
            self.assertIn("Closed 1 local tunnel(s).", out_s)

        self.assertIsNone(ts.load_tunnel_record(self.cfg, "agents-fsn1", "a"))
        # Tunnel for a different proxy_host stays untouched
        self.assertIsNotNone(ts.load_tunnel_record(self.cfg, "other-proxy", "b"))
        self.assertTrue(s2.exists())


if __name__ == "__main__":
    unittest.main()
