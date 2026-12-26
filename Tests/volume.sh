#!/bin/bash
# Optional macOS integration test. Only fill the private disposable disk image.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/build/volume.XXXXXX")
mount="$work/test"
mkdir "$mount"
hdiutil create -quiet -size 40m -fs HFS+ -volname FolioBudgetTest "$work/test.dmg"
hdiutil attach -quiet -nobrowse -mountpoint "$mount" "$work/test.dmg"
trap 'hdiutil detach -quiet "$mount"' EXIT
PYTHONDONTWRITEBYTECODE=1 python3 - "$mount" <<'PY'
import os, sys, subprocess, zipfile, shutil
from pathlib import Path
sys.path.insert(0,'Tests')
from test_folio import Books,APP
mnt=Path(sys.argv[1])
b=Books()
b.setUp()
try:
    assert mnt.stat().st_dev!=b.p.stat().st_dev and shutil.disk_usage(mnt).total<=42*1024**2
    b.html('<img alt="one" src="рисунки/тест%201.png"/>')
    out=mnt/'result.epub'
    out.write_bytes(b'old')
    subprocess.run([APP,'--convert',b.i,out],check=True)
    b.o=out
    data,_,_=b.read()
    assert data['EPUB/chapter-0001.xhtml'].count(b'<img ')==1
    old=out.read_bytes()
    print('other volume HTML',b.i.stat().st_size,len(old),'1 slot OK')
    src=b.p/'source.epub'
    src.write_bytes(old)
    copy=mnt/'copy.epub'
    subprocess.run([APP,'--epub',src,copy],check=True)
    assert copy.read_bytes()==old
    print('other volume EPUB',len(old),copy.stat().st_size,'identical')
    with (mnt/'fill').open('wb',buffering=0) as f:
        try:
            for n in range(12000): f.write(b'x'*4096)
        except OSError as e: assert e.errno==28
    r=subprocess.run([APP,'--convert',b.i,out],capture_output=True)
    assert r.returncode==1 and old==out.read_bytes()==src.read_bytes() and not list(mnt.glob('.folio-*')),r
    print('full volume',len(old),out.stat().st_size,r.stderr.decode().strip())
finally:
    b.doCleanups()
PY
