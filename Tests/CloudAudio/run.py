"""Run the real Mac client against a disposable, loopback-only WSGI library."""
import base64
import json
import hashlib
import os
from pathlib import Path
import secrets
import sqlite3
import subprocess
import sys
import tempfile
import threading
from wsgiref.simple_server import make_server

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
sys.dont_write_bytecode = True
from SoundCloudService.service import Library

with tempfile.TemporaryDirectory() as tmp:
    tokens = [secrets.token_urlsafe(40) for _ in range(4)]
    db = Path(tmp) / "qa.sqlite"
    backend = Library(db, {hashlib.sha256(key.encode()).hexdigest(): str(i) for i, key in enumerate(tokens)})
    failures = {"DELETE", "POST", "lost-response", "lost-sync"}
    restore_requests = []
    def transient(env, start):
        method = env["REQUEST_METHOD"]
        for owner in (2, 3):
            if env.get("HTTP_AUTHORIZATION") == "Bearer " + tokens[owner]:
                restore_requests.append((owner, method, env["PATH_INFO"]))
                if owner == 2 and len(restore_requests) == 1:
                    start("503 Service Unavailable", [("Content-Length", "0"), ("Cache-Control", "no-store")])
                    return [b""]
                return backend(env, start)
        if method == "POST":
            name = json.loads(base64.b64decode(env["HTTP_X_AUDIO_META"]))["name"]
            if name in ("lost-response", "lost-sync") and name in failures:
                backend(env, lambda *args: None)
                failures.remove(name)
                start("503 Service Unavailable", [("Content-Length", "0")])
                return [b""]
        if method in failures and env.get("HTTP_AUTHORIZATION") == "Bearer " + tokens[0]:
            env["wsgi.input"].read(int(env.get("CONTENT_LENGTH") or 0))
            failures.remove(method)
            start("503 Service Unavailable", [("Content-Length", "0")])
            return [b""]
        return backend(env, start)
    with make_server("127.0.0.1", 0, transient) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp, QA_SOUND_A=tokens[0], QA_SOUND_B=tokens[1],
                   QA_SOUND_SAVED=tokens[2], QA_SOUND_WRONG=tokens[3],
                   QA_SOUND_URL="http://127.0.0.1:%d" % server.server_port)
        try:
            subprocess.run([sys.argv[1], "--selftest", "--sounds"], env=env, check=True, timeout=90)
            # One 503, one manual retry, three forced syncs, then the mismatched account.
            assert restore_requests == [(i, "GET", "/v1/sounds") for i in (2, 2, 2, 2, 2, 3)], restore_requests
            with sqlite3.connect(db) as con:
                assert con.execute("SELECT count(*) FROM sounds").fetchone()[0] == 0
                assert con.execute("SELECT count(*) FROM uploads WHERE sound IS NOT NULL").fetchone()[0] == 0
            assert not failures
            print("PASS server has no audio blobs or rows after batch delete")
        finally:
            server.shutdown()
