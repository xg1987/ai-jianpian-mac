"""Private sound library. Mount application behind an HTTPS reverse proxy."""
import base64
import binascii
import hashlib
import json
import math
import os
import re
import sqlite3
import time
import uuid
from contextlib import closing
from http import HTTPStatus

LIMIT = 64 * 1024 * 1024
QUOTA = 4 * 1024 * 1024 * 1024
FIELDS = "id, name, kind, style, seconds, ext, digest, original, favorite, used, signature"


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()


def label(value):
    if not isinstance(value, str) or not 1 <= len(value.strip()) <= 64 or not value.isprintable():
        raise ValueError()
    return value.strip()


def read_body(env, limit):
    size = int(env.get("CONTENT_LENGTH") or 0)
    if not 0 < size <= limit:
        raise ValueError()
    data = env["wsgi.input"].read(size)
    if len(data) != size:
        raise ValueError()
    return data


class Library:
    def __init__(self, path, accounts):
        self.path = path
        self.accounts = accounts  # SHA-256 of a random access token -> stable account ID
        if not accounts or not all(re.fullmatch("[a-f0-9]{64}", k) and
                                   re.fullmatch("[a-zA-Z0-9_-]{1,64}", v) for k, v in accounts.items()):
            raise ValueError("Invalid account configuration")
        with closing(sqlite3.connect(path)) as db:
            db.execute("PRAGMA auto_vacuum=FULL")
            db.execute("""CREATE TABLE IF NOT EXISTS sounds(
                owner TEXT, id TEXT, name TEXT, kind TEXT, style TEXT, seconds REAL,
                ext TEXT, digest TEXT, original INTEGER, favorite INTEGER DEFAULT 0,
                used INTEGER DEFAULT 0, signature TEXT, audio BLOB NOT NULL,
                PRIMARY KEY(owner,id), UNIQUE(owner,digest))""")

            # Receipts survive deletion, without retaining audio, titles or content hashes.
            db.execute("""CREATE TABLE IF NOT EXISTS uploads(
                owner TEXT, operation TEXT, sound TEXT, PRIMARY KEY(owner,operation))""")
            db.execute("CREATE INDEX IF NOT EXISTS receipt_sound ON uploads(owner,sound)")

    def __call__(self, env, start_response):
        def send(code, body=b"", mime="application/json"):
            start_response(str(code) + " " + HTTPStatus(code).phrase, [
                ("Cache-Control", "private, no-store"), ("Content-Type", mime),
                ("Content-Length", str(len(body))), ("X-Content-Type-Options", "nosniff")])
            return [body]

        token = env.get("HTTP_AUTHORIZATION", "")
        if not token.startswith("Bearer ") or len(token) < 39:
            return send(401)
        owner = self.accounts.get(hashlib.sha256(token[7:].encode()).hexdigest())
        if not owner:
            return send(401)
        path = re.fullmatch(r"/v1/sounds(?:/([a-f0-9-]{36}))?", env["PATH_INFO"])
        if not path:
            return send(404)
        key, method = path[1], env["REQUEST_METHOD"]
        try:
            with closing(sqlite3.connect(self.path, timeout=10)) as db:
                db.row_factory = sqlite3.Row
                db.execute("PRAGMA secure_delete=ON")
                if method == "GET" and key:
                    item = db.execute("SELECT audio FROM sounds WHERE owner=? AND id=?", (owner, key)).fetchone()
                    return send(200, item[0], "application/octet-stream") if item else send(404)
                if method == "POST" and not key:
                    # Never hold the SQLite writer lock while a client streams audio.
                    data = read_body(env, LIMIT)
                db.execute("BEGIN" if method == "GET" else "BEGIN IMMEDIATE")
                if method == "POST" and not key:
                    meta = json.loads(base64.b64decode(env.get("HTTP_X_AUDIO_META", ""), validate=True))
                    operation = str(uuid.UUID(meta["operation"]))
                    seconds, kind, ext = meta["seconds"], meta["kind"], meta["ext"]
                    signature = meta["signature"]
                    if (kind not in ("music", "effect") or ext not in ("wav", "m4a", "mp3", "aif", "aiff", "caf")
                            or not math.isfinite(seconds) or not 0 < seconds <= 600
                            or type(meta["original"]) is not bool or not re.fullmatch("[0-9a-f]{32}", signature)):
                        return send(400)
                    digest = hashlib.sha256(data).hexdigest()
                    if digest != meta["digest"]:
                        return send(400)
                    receipt = db.execute("SELECT sound FROM uploads WHERE owner=? AND operation=?",
                                         (owner, operation)).fetchone()
                    current = db.execute("SELECT id,kind FROM sounds WHERE owner=? AND digest=?",
                                         (owner, digest)).fetchone()
                    if receipt and not receipt[0]:
                        return send(410)
                    if receipt and (not current or receipt[0] != current[0]):
                        return send(409)
                    if current and current["kind"] != kind:
                        return send(409)
                    if not current:
                        sound = str(uuid.uuid4())
                        size, count = db.execute("SELECT sum(length(audio)),count(*) FROM sounds WHERE owner=?", (owner,)).fetchone()
                        if (size or 0) + len(data) > QUOTA or count >= 5000:
                            return send(507)
                        db.execute("""INSERT INTO sounds(owner,id,name,kind,style,seconds,ext,digest,original,signature,audio)
                                    VALUES(?,?,?,?,?,?,?,?,?,?,?)""",
                                   (owner, sound, label(meta["name"]), kind, label(meta["style"]),
                                    seconds, ext, digest, meta["original"], signature, data))
                    if not receipt:
                        db.execute("INSERT INTO uploads VALUES(?,?,?)",
                                   (owner, operation, current[0] if current else sound))
                elif method == "DELETE" and not key:
                    ids = json.loads(read_body(env, 256 * 1024))["ids"]
                    if not isinstance(ids, list) or not 1 <= len(ids) <= 5000:
                        return send(400)
                    targets = [(owner, str(uuid.UUID(x))) for x in ids]
                    db.executemany("UPDATE uploads SET sound=NULL WHERE owner=? AND sound=?", targets)
                    db.executemany("DELETE FROM sounds WHERE owner=? AND id=?", targets)
                elif method == "PATCH" and key:
                    patch = json.loads(read_body(env, 2048))
                    if not isinstance(patch, dict) or len(patch) != 1:
                        return send(400)
                    field, value = next(iter(patch.items()))
                    if field == "name":
                        value = label(value)
                    elif field == "used" and value is True:
                        value = time.time_ns() // 1_000_000
                    elif field != "favorite" or type(value) is not bool:
                        return send(400)
                    if not db.execute(f"UPDATE sounds SET {field}=? WHERE owner=? AND id=?",
                                      (value, owner, key)).rowcount:
                        return send(404)
                elif method != "GET":
                    return send(405)
                rows = [dict(row) for row in db.execute(
                    f"SELECT {FIELDS} FROM sounds WHERE owner=? ORDER BY rowid DESC", (owner,))]
                pending = env.get("HTTP_X_PENDING_UPLOADS", "").split(",")
                if len(pending) > 64:
                    return send(400)
                receipts = {}
                for op in pending:
                    if op:
                        row = db.execute("SELECT sound FROM uploads WHERE owner=? AND operation=?",
                                         (owner, str(uuid.UUID(op)))).fetchone()
                        if row:
                            receipts[op] = row[0] or ""
                db.commit()
                return send(200, encode({"account": owner, "items": rows, "receipts": receipts}))
        except (ValueError, TypeError, KeyError, AttributeError, OverflowError, binascii.Error):
            return send(400)
        except sqlite3.Error:
            return send(503)


def application():
    return Library(os.environ["SOUND_DATABASE"], json.loads(os.environ["SOUND_ACCOUNTS"]))


if __name__ == "__main__":
    from wsgiref.simple_server import make_server
    os.umask(0o077)
    with make_server("127.0.0.1", int(os.getenv("PORT", "8787")), application()) as server:
        server.serve_forever()
