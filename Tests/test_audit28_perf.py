"""Opt-in apples-to-apples measurement of actual Publication open/save.
Usage: python3 Tests/test_audit28_perf.py BASE CURRENT
Both are test_audit28_perf.m binaries built with identical compiler flags.
"""
import json, os, pathlib, statistics, subprocess, sys, tempfile, zipfile
from test_budget import make
from test_prose_audit import epub

bins=[pathlib.Path(x).resolve() for x in sys.argv[1:]]
assert len(bins)==2 and all(x.is_file() for x in bins)
with tempfile.TemporaryDirectory() as tmp:
    root=pathlib.Path(tmp)
    home=root/'home';home.mkdir()
    env=dict(os.environ,CFFIXED_USER_HOME=str(home))
    def run(binary,src,out,mode):
        if out.exists():out.unlink()
        r=subprocess.run([binary,src,out,mode],env=env,capture_output=True,timeout=60)
        if r.returncode:raise RuntimeError(r.stderr.decode())
        return json.loads(r.stdout)
    out=root/'out.epub'
    for mib in (0,32,64,128):
        src=root/f'{mib}.epub';make(src,{})
        with zipfile.ZipFile(src,'a',compression=zipfile.ZIP_DEFLATED) as z:
            for i in range(mib//32):
                z.writestr(f'META-INF/pad-{i}.bin',b'm'*32*1024*1024,compress_type=8)
        before=src.read_bytes()
        rows=[[],[]]
        for trial in range(3):
            for i in (0,1):
                rows[i].append(run(bins[i],src,out,'rss'))
                assert src.read_bytes()==before==out.read_bytes()
        def median(v):
            return {k:round(statistics.median(x[k] for x in v),4) for k in v[0]}
        print(f'{mib} MiB',json.dumps([median(r) for r in rows]),flush=True)
    src=root/'prose.epub';epub(src,'<p>Some text <em>italics</em> and a few other words.</p>'*30000)
    stable=root/'stable.epub';run(bins[0],src,stable,'rss')
    before=stable.read_bytes()
    rows=[[],[]]
    for trial in range(3):
        for i in (0,1):
            rows[i].append(run(bins[i],stable,out,'inspect'))
            assert out.read_bytes()==before==stable.read_bytes()
    print('30,000 paragraphs no-op',json.dumps([median(r) for r in rows]),flush=True)
