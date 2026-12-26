"""macOS paired CLI benchmark. Supply release paths as arguments."""
from pathlib import Path
import json,os,sys,statistics,time,zipfile,re
from test_folio import Books,APP

def payload(path):
    with zipfile.ZipFile(path) as book:
        assert not book.testzip()
        files={}
        for name in book.namelist():
            if name.endswith('/'):continue
            data=book.read(name)
            if name.endswith(('.ncx','.opf')):
                data=re.sub(rb'urn:uuid:[0-9a-f-]{36}',b'UUID',data)
                data=re.sub(rb'(<meta property="dcterms:modified">)[^<]+',rb'\1DATE',data)
            files[name]=data
        return files

def main():
    apps=[Path(p).resolve() for p in sys.argv[1:]] or [APP]
    b=Books()
    b.setUp()
    try:
        for chapters,n,kind in [(1,1000,'rich'),(1,10000,'rich'),(100,100,'rich'),(500,20,'rich'),(2000,5,'rich'),(1,30000,'rich'),(1,30000,'plain'),(100,100,'online'),(1,1000,'images')]:
            sentence='Some text with <em>italics</em> and a few other words. '
            if kind=='plain':sentence='Some text with italics and a few other words.'.ljust(len(sentence))
            p='<p>'+sentence*2+'</p>'
            if kind=='images':
                import random,struct,zlib
                def chunk(t,d):
                    return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
                rng=random.Random(23)
                for i in range(8):
                    raw=b''.join(b'\0'+rng.getrandbits(1024*24).to_bytes(3072,'big') for _ in range(768))
                    (b.p/f'{i}.png').write_bytes(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',1024,768,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b''))
                p+=''.join(f'<img src="{i}.png" alt="image"/>' for i in range(8))
            b.html(''.join(f'<div class="meta group"><h2 class="heading">Chapter {i}</h2></div><div class="userstuff">'+p*n+'</div>' for i in range(chapters)),chaptered=True)
            b.i.write_text(b.i.read_text().replace('<a rel="author">','<a rel="author" href="https://archiveofourown.org/users/Example">'))
            samples=[[] for _ in apps]
            ref=None
            for turn in range(int(os.getenv('RUNS','3'))):
                for i in (list(range(len(apps)))[::(-1)**turn]):
                    app=str(apps[i])
                    args=[app,'--convert',str(b.i),str(b.o)]
                    if kind=='online':args.append('--download-images')
                    start=time.perf_counter()
                    pid=os.posix_spawn(app,args,os.environ)
                    _,status,r=os.wait4(pid,0)
                    elapsed=time.perf_counter()-start
                    assert status==0,status
                    samples[i].append([round(elapsed,4),round(r.ru_maxrss/1048576,2),b.o.stat().st_size])
                    content=payload(b.o)
                    if ref is None:ref=content
                    assert content==ref, [key for key in set(content)|set(ref) if content.get(key)!=ref.get(key)]
            print(json.dumps(dict(chapters=chapters,paragraphs=n*chapters,kind=kind,html=b.i.stat().st_size,samples=samples,median=[[statistics.median(c) for c in zip(*runs)] for runs in samples])),flush=True)
    finally:b.doCleanups()
if __name__=='__main__':main()
