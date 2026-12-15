#!/usr/bin/env python3
"""Test the packaged Mac binary against an existing classroom short, without editing it.

The .room must contain a course selection, linked audio, automatic captions
with embedded recognition, and the classroom cover. Source media must be online.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


if len(sys.argv) != 3:
    sys.exit("Usage: python3 test.py <Editroom executable> <finished classroom .room>")
binary, fixture = (Path(p).resolve(strict=True) for p in sys.argv[1:])
with tempfile.TemporaryDirectory(prefix="editroom-export-check-") as directory:
    root = Path(directory)
    home = root / "home"
    (home / "Library" / "Application Support").mkdir(parents=True)
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home))
    for args in (["--save-safety", root, "-autosave", "YES"],
                 ["--export-safety", fixture, root]):
        subprocess.run([binary, "--selftest", *args], env=env, check=True, timeout=90)
