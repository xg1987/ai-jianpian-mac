"""Run against the built app and a read-only classroom short with both picture and captions."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

if len(sys.argv) != 3:
    raise SystemExit("Usage: python3 test.py <Editroom executable> <finished classroom .room>")
binary, fixture = (Path(p).resolve(strict=True) for p in sys.argv[1:])
with tempfile.TemporaryDirectory(prefix="smart-cut-undo-") as root:
    root = Path(root)
    home = root / "home"
    (home / "Library" / "Application Support").mkdir(parents=True)
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    for phase in ("edit", "reopen"):
        subprocess.run([binary, "--selftest", "--smart-cut-undo", fixture, root, phase],
                       check=True, timeout=40, env=env)
