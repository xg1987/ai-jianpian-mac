#!/usr/bin/env python3
"""Run macOS archive transfers through real GitHub CLI and URLSession against a local fixture."""
import fcntl
import http.server
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import threading
import time

tests = Path(__file__).resolve().parent
root = tests.parents[1]
gh = shutil.which("gh")
assert gh, "Install gh to exercise its real output and interruption behavior."
part = 128 * 1024 + 91


def wait_for_prefix(directory, size):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        files = list(directory.glob("*.partial"))
        if files and files[0].stat().st_size == size:
            return True
        time.sleep(.01)
    return False


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        received = self.headers.get("Range")
        start = int(received[6:-1]) if received else 0
        mode = self.server.mode
        self.server.requests.append(received)
        data = self.server.data
        if mode == "offline":
            self.connection.shutdown(socket.SHUT_RDWR)
            return
        if mode in ("auth", "limited"):
            self.send_response(403)
            if mode == "limited":
                self.send_header("X-RateLimit-Remaining", "0")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if mode == "416" and start:
            self.send_response(416)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if mode == "ignore":
            start = 0
        self.send_response(206 if start else 200)
        if start:
            offset = start + 1 if mode == "wrong" else start
            self.send_header("Content-Range", f"bytes {offset}-{len(data)-1}/{len(data)}")
        self.send_header("Content-Length", str(len(data) - start))
        self.end_headers()
        if mode in ("interrupt", "pause", "flap", "early-flap"):
            sent = 0 if mode == "early-flap" else part
            self.wfile.write(data[start:start + sent])
            self.wfile.flush()
            if mode == "pause":
                self.server.resume.wait(timeout=12)
            else:
                # A socket flush only hands bytes to TCP. Wait for the real client checkpoint
                # when testing a nonzero resume; early-flap covers disconnecting before it exists.
                if sent and not wait_for_prefix(self.server.active_cache, start + sent):
                    self.server.checkpoint_error = f"prefix of {start + sent} bytes never reached disk"
                self.server.mode = "offline" if mode == "interrupt" else "normal"
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            return
        if mode == "corrupt":
            data = data[:-1] + bytes([data[-1] ^ 1])
        self.wfile.write(data[start:])


with tempfile.TemporaryDirectory(prefix="yichen-update-resume-") as folder:
    work = Path(folder)
    binary = work / "verify"
    subprocess.run(["swiftc", "-O", str(root / "Editroom/App/ReleaseArchive.swift"),
                    str(root / "Editroom/App/PrivateReleaseSource.swift"), str(tests / "Driver.swift"), "-o", binary], check=True)
    subprocess.run([binary, "generate", work], check=True)
    cache_root = work / "archive-cache"
    cache_root.mkdir(mode=0o700)

    def entry(index, size, age=0):
        path = cache_root / f"{index}-100-{'a'*64}.partial"
        path.write_bytes(bytes(size))
        os.utime(path, (time.time(), time.time() - age))
        return path

    full = entry(1, 100)
    resume = entry(2, 70)
    over_budget = entry(3, 60, 180)
    old = entry(4, 10, 8 * 86400)
    locked = entry(5, 100)
    linked = entry(6, 100)
    linked.unlink()
    linked.symlink_to(work / "fixture.zip")
    hardlink = entry(7, 100)
    os.link(hardlink, work / "original")
    foreign = cache_root / "export.partial"
    foreign.write_bytes(b"untouched")
    os.utime(foreign, (1, 1))
    folder_link = work / "redirect"
    folder_link.symlink_to(cache_root)
    subprocess.run([binary, "prune", folder_link], check=True)
    assert full.exists()
    with locked.open("rb") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        subprocess.run([binary, "prune", cache_root], check=True)
        assert locked.exists()
    assert not any(p.exists() for p in [full, over_budget, old])
    assert resume.read_bytes() == bytes(70) and foreign.read_bytes() == b"untouched"
    assert linked.is_symlink() and hardlink.samefile(work / "original")
    subprocess.run([binary, "prune", cache_root], check=True)
    assert not locked.exists() and resume.exists()
    print("PASS update cache cleanup, quota, live lock, resume, foreign files and links", flush=True)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
    server.data = (work / "fixture.zip").read_bytes()
    server.requests = []
    server.resume = threading.Event()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/asset"
    env = dict(os.environ, GH_CONFIG_DIR=str(work / "gh"), GH_TOKEN="local-test-only",
               GH_HOST="github.com", NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
    for transport in ("token", "gh"):
        def args(cache, asset_id):
            return [binary, "download", work, transport, url, f"{transport}-{cache}", str(asset_id), gh]

        huge = args("no-space", 201)
        huge[1] = "oversize"
        server.requests.clear()
        server.mode = "normal"
        probe = subprocess.run(huge, capture_output=True, text=True, env=env, timeout=10, check=True)
        assert probe.stdout.strip() == "low disk" and not server.requests
        print("PASS", transport, "low space blocked before transfer", flush=True)

        def run(mode, cache, asset_id=101):
            server.mode = mode
            server.requests.clear()
            server.active_cache = work / f"{transport}-{cache}"
            server.checkpoint_error = None
            result = subprocess.run(args(cache, asset_id), capture_output=True, text=True, env=env, timeout=22, check=True)
            assert server.checkpoint_error is None, (transport, mode, server.checkpoint_error)
            return result.stdout.strip(), server.requests.copy()

        def prime(cache, asset_id=101):
            server.mode = "pause"
            server.resume.clear()
            proc = subprocess.Popen(args(cache, asset_id), env=env, stdout=subprocess.DEVNULL)
            try:
                assert wait_for_prefix(work / f"{transport}-{cache}", part), "partial data never reached disk"
            finally:
                proc.kill()
                proc.wait()
                server.resume.set()

        for mode, expected in (("normal", [f"bytes={part}-"]), ("ignore", [f"bytes={part}-"]),
                               ("416", [f"bytes={part}-", None])):
            prime(mode)
            assert run(mode, mode) == ("verified", expected), (transport, mode, server.requests)
            assert run("offline", mode) == ("verified", [])
        for mode, retry in (("early-flap", None), ("flap", f"bytes={part}-")):
            actual = run(mode, mode)
            assert actual == ("verified", [None, retry]), (transport, mode, actual)
        prime("wrong")
        assert run("wrong", "wrong") == ("invalid", [f"bytes={part}-"])
        assert run("normal", "wrong") == ("verified", [f"bytes={part}-"])
        prime("changed-id")
        assert run("normal", "changed-id", 102) == ("verified", [None])
        assert run("corrupt", "corrupt") == ("invalid", [None])
        assert run("normal", "corrupt") == ("verified", [None])
        assert run("auth", "auth") == ("authorization", [None])
        assert run("limited", "rate") == ("http 403", [None])
        problem, attempts = run("interrupt", "offline")
        assert problem.startswith("network") and len(attempts) >= 2, (transport, problem, attempts)
        result, attempts = run("normal", "offline")
        assert result == "verified" and attempts == [f"bytes={part}-"], (transport, result, attempts)
        print(transport, "passed interrupt/relaunch, resume, ignored range, 416, wrong range, asset identity, signature, auth and rate limit", flush=True)
    server.shutdown()
