"""No user cache or live QA workspace is a target of these cleanup tests."""
from pathlib import Path
import fcntl
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import qa_workspace as qa


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.root = self.base / "qa"
        self.root.mkdir(mode=0o700)
        self.original = self.base / "source.mp4"
        self.original.write_bytes(b"original")

    def execute(self, script, **kwargs):
        return qa.run([sys.executable, "-c", script, str(self.original)], root=self.root, **kwargs)

    def test_success_failure_and_link(self):
        for code in [0, 23]:
            result = self.execute("""
import os, sys
from pathlib import Path
root = Path(os.environ["QA_SCRATCH"])
for key in ["TMPDIR", "CLANG_MODULE_CACHE_PATH", "npm_config_cache"]:
    assert root in Path(os.environ[key]).parents
(root / "source.mp4").symlink_to(sys.argv[1])
(root / "Test.app").mkdir()
(root / "Models").mkdir()
(root / "Models/model").write_bytes(bytes(1000))
sys.exit(int(%s))
""" % code)
            self.assertEqual(result, code)
            self.assertEqual(list(self.root.iterdir()), [])
            self.assertEqual(self.original.read_bytes(), b"original")

    def test_reserve_and_oversize(self):
        with self.assertRaises(qa.StorageError):
            self.execute("raise AssertionError()", reserve=10**18)
        with self.assertRaises(qa.StorageError):
            self.execute('import os,time; open(os.environ["QA_SCRATCH"]+"/test","wb").truncate(9000); time.sleep(20)', limit=4096)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_forbid_weight_and_source_copies(self):
        for name in ("source.mp4", "ggml-large-v3.bin", "sha256-1234"):
            with self.assertRaisesRegex(qa.StorageError, "不应复制"):
                self.execute(f'import os; open(os.environ["QA_SCRATCH"]+"/{name}", "wb").truncate(128 * 1024**2)')
            self.assertEqual(list(self.root.iterdir()), [])

    def test_killed_supervisor(self):
        # A surviving child must be left alone. Its scratch is reclaimed on
        # the next run after it exits, even though no finally block ran.
        code = """
import sys
from pathlib import Path
import qa_workspace as qa
qa.run(["/bin/sh", "-c", 'touch "$QA_SCRATCH/ready"; while ! test -e "$QA_SCRATCH/done"; do sleep .1; done'],
       root=Path(sys.argv[1]))
"""
        proc = subprocess.Popen([sys.executable, "-B", "-c", code, self.root], cwd=Path(qa.__file__).parent)
        try:
            deadline = time.monotonic() + 8
            while not list(self.root.glob("*/ready")):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.02)
            run = next(self.root.iterdir())
            pid = int((run / ".lease").read_text().split()[1])
            proc.kill()
            proc.wait(timeout=5)
            self.assertEqual(self.execute("pass"), 0)
            self.assertTrue((run / "ready").exists())
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)
            for item in self.root.glob("*/ready"):
                (item.parent / "done").touch()
        while qa.group_alive(pid):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.02)
        self.assertEqual(self.execute("pass"), 0)
        self.assertFalse(run.exists())

    def test_scoped_recovery(self):
        def folder(index):
            path = self.root / f"run-{index:032x}"
            path.mkdir(mode=0o700)
            (path / ".lease").write_text(qa.identity(path) + " 99999999")
            return path
        stopped, locked, invalid, live, other = [folder(i) for i in range(5)]
        (stopped / "inputs").symlink_to(self.base)
        (invalid / ".lease").write_text("other 99999999")
        (live / ".lease").write_text(qa.identity(live) + f" {os.getpgrp()}")
        (other / ".lease").unlink()
        (other / ".lease").symlink_to(self.original)
        (self.root / "course.room").write_bytes(b"project")
        with (locked / ".lease").open() as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertEqual(self.execute("pass"), 0)
            self.assertFalse(stopped.exists())
            self.assertTrue(all(p.exists() for p in [invalid, live, locked, other]))
            self.assertEqual(self.original.read_bytes(), b"original")
            self.assertEqual((self.root / "course.room").read_bytes(), b"project")

    def test_reject_root_redirect(self):
        self.root.rmdir()
        self.root.symlink_to(self.base)
        with self.assertRaises(qa.StorageError):
            self.execute("pass")
        self.assertTrue(self.original.exists())

    def test_termination_and_concurrent_runs(self):
        script = """
import os, signal, sys
from pathlib import Path
import qa_workspace as qa
signal.signal(signal.SIGTERM, qa.interrupted)
qa.run(["/bin/sleep","30"],root=Path(sys.argv[1]))
"""
        proc = subprocess.Popen([sys.executable, "-B", "-c", script, self.root], cwd=Path(qa.__file__).parent)
        try:
            deadline = time.monotonic() + 8
            while not any(p.stat().st_size for p in self.root.glob("*/.lease")):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.02)
            active = list(self.root.iterdir())
            self.assertEqual(self.execute("pass"), 0)
            self.assertEqual(list(self.root.iterdir()), active)
        finally:
            proc.terminate()
            proc.wait(timeout=10)
        self.assertEqual(proc.returncode, 128 + signal.SIGTERM)
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
