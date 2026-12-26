"""Force the three JPEG levels with distinct, high entropy JPEG streams."""
import os, subprocess, tempfile, struct, zipfile
from pathlib import Path
import test_budget as t
from test_folio import APP

with tempfile.TemporaryDirectory() as root:
    p=Path(root)
    images={}
    for i in range(40):
        a,b=p/'photo.png',p/'photo.jpg'
        a.write_bytes(t.noise(i,1200,1200))
        subprocess.run(['sips','-s','format','jpeg','-s','formatOptions','98',a,'--out',b],capture_output=True,check=True)
        images[f'{i}.jpg']=b.read_bytes()
    for n in (40,34):
        images=dict(list(images.items())[:n])
        src=p/f'source-{n}.epub'
        t.make(src,images)
        t.inspect(src,len(images))
        before=t.digest(src)
        print('JPEG',len(images),src.stat().st_size)
        for app in [os.getenv('FOLIO_BASE'),APP]:
            if not app: continue
            dest=p/(str(n)+('current.epub' if app==APP else 'base.epub'))
            r=subprocess.run([app,'--epub',src,dest],capture_output=True,text=True,timeout=140)
            assert before==t.digest(src)
            if r.returncode:
                assert n==40 and app==APP and r.returncode==1 and not dest.exists() and '24000000' in r.stderr
                print('rejected',r.stderr.strip())
                continue
            t.inspect(dest,len(images))
            with zipfile.ZipFile(dest) as z:
                widths=[]
                for name in images:
                    d=z.read(name)
                    k=d.find(b'\xff\xc0')
                    assert k>0
                    widths.append(struct.unpack_from('>H',d,k+7)[0])
                print(dest.name,dest.stat().st_size,{w:widths.count(w) for w in set(widths)})
            if app==APP:
                assert n==34 and 960 in widths and dest.stat().st_size<=24000000 and set(widths)<={960,1080,1200}
                again=p/'again.epub'
                subprocess.run([app,'--epub',dest,again],check=True)
                assert t.digest(again)==t.digest(dest)
                t.epubcheck(dest)
