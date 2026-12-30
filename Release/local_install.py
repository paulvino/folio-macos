"""Promote a completely prepared local app/DMG pair without disturbing old outputs.

Each rename is atomic on the dist volume. If the second fails, roll back the
first. Keep any previous bundle in the private staging directory if rollback
itself fails; never let build.sh's temporary packaging cleanup erase it.
"""
import ctypes
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile

SWAP, EXCL = 2, 4  # Darwin renamex_np, same-volume swap and exclusive rename.

def atomic_rename(source, target, flags):
    lib = ctypes.CDLL(None, use_errno=True)
    lib.renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    lib.renamex_np.restype = ctypes.c_int
    if lib.renamex_np(os.fsencode(source), os.fsencode(target), flags):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), str(target))

def digest(path):
    sha = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024*1024), b''):
            sha.update(chunk)
    return sha.digest()

def prepare(app, dmg, candidate):
    target = candidate / 'Folio.app'
    image = candidate / 'Folio.dmg'
    subprocess.run(['/usr/bin/ditto', str(app), str(target)], check=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep', '--all-architectures',
                    str(target)], check=True)
    subprocess.run([sys.executable, str(Path(__file__).with_name('compare.py')), str(app), str(target)], check=True)
    shutil.copyfile(dmg, image)
    if digest(image) != digest(dmg):
        raise OSError('Copied DMG differs from verified image')

def promote(app, dmg, dist, *, prepare_pair=prepare, rename=atomic_rename):
    dist = Path(dist).absolute()
    if not dist.is_dir() or dist.is_symlink():
        raise ValueError('Local dist must be a real directory')
    lock = dist / '.local.lock'
    fd = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    pending = None
    preserve = False
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError('Invalid local promotion lock')
        fcntl.flock(fd, fcntl.LOCK_EX)
        pending = Path(tempfile.mkdtemp(prefix='.local.', dir=dist))
        # Never move existing outputs out of place while copying/verifying.
        prepare_pair(Path(app), Path(dmg), pending)
        pairs = [(pending / 'Folio.app', dist / 'Folio.app'),
                 (pending / 'Folio.dmg', dist / 'Folio.dmg')]
        plan = []
        for i, (src, dest) in enumerate(pairs):
            expected = stat.S_ISDIR if i == 0 else stat.S_ISREG
            if not expected(src.lstat().st_mode):
                raise ValueError('Unexpected prepared file type')
            exists = os.path.lexists(dest)
            if exists and not expected(dest.lstat().st_mode):
                raise ValueError('Unexpected existing local output file type')
            plan.append((src, dest, SWAP if exists else EXCL))
        completed = []
        # Don't let an asynchronous interrupt land between a successful rename
        # and recording it for rollback. SIGKILL can still terminate a process;
        # its staging directory then intentionally survives.
        mask = signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT, signal.SIGTERM})
        try:
            try:
                for src, dest, mode in plan:
                    rename(src, dest, mode)
                    completed.append((src, dest, mode))
            except BaseException:
                try:
                    for src, dest, mode in reversed(completed):
                        # Swap back when the old output exists in staging, or
                        # exclusively move the newly created target out again.
                        rename(dest, src, mode)
                except BaseException as error:
                    preserve = True
                    raise RuntimeError(f'Rollback blocked. Previous local outputs retained at {pending}; do not remove it.') from error
                raise
        finally:
            signal.pthread_sigmask(signal.SIG_SETMASK, mask)
    finally:
        try:
            if pending is not None and not preserve:
                shutil.rmtree(pending)
        finally:
            os.close(fd)

if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit('Usage: local_install.py signed.app verified.dmg existing-dist')
    promote(*sys.argv[1:])
