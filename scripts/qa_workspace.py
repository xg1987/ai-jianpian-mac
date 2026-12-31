#!/usr/bin/env python3
"""Own only disposable QA data. Never collect arbitrary build/output directories."""
import fcntl
import os
from contextlib import contextmanager
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import time
import uuid

# Foundation standardizes /private/tmp to /tmp for the application support URL.
ROOT = Path("/tmp") / f"editroom-qa-v1-{os.getuid()}"
RESERVE = 10 * 1024**3
LIMIT = 6 * 1024**3


class StorageError(RuntimeError):
    pass


def check_free(path, reserve=RESERVE):
    if shutil.disk_usage(path).free < reserve:
        raise StorageError(f"磁盘可用空间不足 {reserve / 1024**3:g} GiB，已暂停测试或构建。")


def private_folder(path):
    s = path.lstat()
    return stat.S_ISDIR(s.st_mode) and s.st_uid == os.getuid() and not s.st_mode & 0o077


def group_alive(group):
    try:
        os.killpg(group, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def identity(path):
    info = path.lstat()
    return f"{path.name}:{info.st_dev}:{info.st_ino}"


def collect(path):
    # A lock alone cannot identify abandoned work. Require the matching original
    # directory, a private regular marker and an exited child process group.
    if not re.fullmatch(r"run-[a-f0-9]{32}", path.name) or not private_folder(path):
        return
    marker = path / ".lease"
    if not stat.S_ISREG(marker.lstat().st_mode):
        return
    try:
        fd = os.open(marker, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return
    with os.fdopen(fd, "rb") as lease:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            return
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        tag, _, group = lease.read(256).partition(b" ")
        if tag != identity(path).encode() or not re.fullmatch(rb"[1-9][0-9]{0,8}", group):
            return
        if not group_alive(int(group)):
            shutil.rmtree(path)


def check_size(path, limit):
    # Count logical bytes to catch repeated large clones even on APFS.
    total = 0
    for directory, _, files in os.walk(path):
        for name in files:
            try:
                item = os.lstat(os.path.join(directory, name))
            except (FileNotFoundError, NotADirectoryError):
                continue
            if stat.S_ISREG(item.st_mode):
                # Even a single cloned large model can later become a private copy.
                if item.st_size >= 128 * 1024**2 and (name.startswith(("ggml-", "sha256-")) or name == "source.mp4"):
                    raise StorageError(f"检测到不应复制的大文件 {name}，请改用原路径。")
                total += item.st_size
                if total > limit:
                    raise StorageError(f"临时测试超过 {limit / 1024**3:g} GiB，请直接引用素材和模型。")


def stop_group(child):
    if not group_alive(child.pid):
        return
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(child.pid, sig)
        except ProcessLookupError:
            break
        for _ in range(20):
            child.poll()
            if not group_alive(child.pid):
                return
            time.sleep(.1)


def recover(root):
    root.mkdir(mode=0o700, exist_ok=True)
    if not private_folder(root) or not shutil.rmtree.avoids_symlink_attacks:
        raise StorageError("临时根目录或文件系统不安全，已停止。")
    for item in root.iterdir():
        try:
            collect(item)
        except FileNotFoundError:
            continue


@contextmanager
def workspace(root, reserve):
    recover(root)
    check_free(root, reserve)
    path = root / ("run-" + uuid.uuid4().hex)
    path.mkdir(mode=0o700)
    original = identity(path)
    with (path / ".lease").open("x+b") as lease:
        fcntl.flock(lease, fcntl.LOCK_EX)
        try:
            yield path, lease
        finally:
            lease.seek(0)
            group = lease.read(256).partition(b" ")[2]
            if group.isdigit() and group_alive(int(group)):
                print("QA 子进程仍在退出，临时目录保留至下次检查。", file=sys.stderr)
            elif path.exists() and identity(path) == original:
                shutil.rmtree(path)


def run(command, root=ROOT, reserve=RESERVE, limit=LIMIT):
    with workspace(root, reserve) as (path, lease):
        tmp = path / "tmp"
        tmp.mkdir()
        env = dict(os.environ, QA_SCRATCH=str(path), TMPDIR=str(tmp),
                   CLANG_MODULE_CACHE_PATH=str(path / "modules"),
                   npm_config_cache=str(path / "npm"), PYTHONDONTWRITEBYTECODE="1")
        child = subprocess.Popen(command, env=env, start_new_session=True,
                                 pass_fds=(lease.fileno(),))
        try:
            lease.write(f"{identity(path)} {child.pid}".encode())
            lease.flush()
            while True:
                try:
                    code = child.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    code = None
                check_free(root, reserve)
                check_size(path, limit)
                if code is not None:
                    return code if code >= 0 else 128 - code
        finally:
            stop_group(child)


def interrupted(signum, frame):
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    os.umask(0o077)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupted)
    try:
        if sys.argv[1:] == ["--check"]:
            recover(ROOT)
            check_free(Path.cwd())
        elif len(sys.argv) > 1:
            sys.exit(run(sys.argv[1:]))
        else:
            sys.exit("usage: python3 scripts/qa_workspace.py COMMAND [ARG ...]")
    except (OSError, StorageError) as error:
        sys.exit(f"QA: {error}")
