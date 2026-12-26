"""Compare bundle contents without following framework aliases."""
import hashlib
from pathlib import Path
import sys

def manifest(root):
    for p in root.rglob('*'):
        if p.is_symlink():
            value = ('link', p.readlink())
        elif p.is_dir():
            value = ('dir',)
        else:
            value = ('file', p.stat().st_mode & 0o111, hashlib.sha256(p.read_bytes()).digest())
        yield p.relative_to(root), value

if dict(manifest(Path(sys.argv[1]))) != dict(manifest(Path(sys.argv[2]))):
    sys.exit('Packaged Folio differs from signed app')
