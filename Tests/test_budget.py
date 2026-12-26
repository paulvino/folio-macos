"""Offline, closed ZIP measurements. Optional FOLIO_BASE and EPUBCHECK_JAR."""
import hashlib, os, random, re, struct, subprocess, tempfile, zipfile, zlib
from pathlib import Path
from xml.etree import ElementTree as ET
from test_folio import APP, Books, png
from test_recovery import bin as binary

def digest(file):
    return hashlib.sha256(file.read_bytes()).digest()

def make(file, images, size=None, broken=False, title="Test"):
    items = ''.join(f'<item id="p{i}" href="{name}" media-type="image/{"png" if name.endswith("png") else "jpeg"}"/>' for i,name in enumerate(images))
    slots = ''.join(f'<img src="{name}" alt="{i}"/>' for i,name in enumerate(images))
    head = '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Test</title></head><body>'
    files = {
        'mimetype':'application/epub+zip',
        'META-INF/container.xml':'<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
        'book.opf':f'''<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:example:123</dc:identifier>
        <dc:title>{title}</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
        <manifest><item id="nav" properties="nav" href="nav.xhtml" media-type="application/xhtml+xml"/>
        <item id="c" href="text.xhtml" media-type="application/xhtml+xml"/>{items}</manifest><spine><itemref idref="c"/></spine></package>''',
        'nav.xhtml':head+'<nav epub:type="toc"><ol><li><a href="text.xhtml#title">Test</a></li></ol></nav></body></html>',
        'text.xhtml':head+'<h1 id="title">Test</h1>'+slots+('<a href="#missing">Broken</a>' if broken else '')+'</body></html>',
        **images}
    def pack():
        with zipfile.ZipFile(file,'w') as z:
            for k,v in files.items():
                z.writestr(k,v,compress_type=0 if k in ('mimetype','META-INF/pad.bin') else 8,compresslevel=9)
    if size:
        files['META-INF/pad.bin']=b''
        pack()
        files['META-INF/pad.bin']=random.Random(size).randbytes(size-file.stat().st_size)
    pack()
    if size: assert file.stat().st_size==size

def inspect(file, slots, cover=False):
    with zipfile.ZipFile(file) as z:
        assert not z.testzip() and z.namelist()[0]=='mimetype' and not z.getinfo('mimetype').compress_type
        op=ET.fromstring(z.read('book.opf'))
        items={i.get('id'):i.get('href') for i in op.find('{*}manifest')}
        assert all(i in z.namelist() for i in items.values())
        assert [items[i.get('idref')] for i in op.find('{*}spine')]==['text.xhtml']
        assert bool(op.find('.//{*}item[@properties="cover-image"]') is not None)==cover
        doc=ET.fromstring(z.read('text.xhtml'))
        assert ET.fromstring(z.read('nav.xhtml')).find('.//{*}a').get('href')=='text.xhtml#title'
        assert doc.find('.//*[@id="title"]') is not None
        pics=doc.findall('.//{*}img')
        assert [i.get('alt') for i in pics]==list(map(str,range(slots)))
        assert all(i.get('src') in items.values() for i in pics)
        return [i.get('src') for i in pics]

def epubcheck(file):
    if os.getenv('EPUBCHECK_JAR'):
        r=subprocess.run([os.environ.get('JAVA','java'),'-jar',os.environ['EPUBCHECK_JAR'],file,'--failonwarnings'],capture_output=True,timeout=90)
        assert not r.returncode,(r.stdout,r.stderr)
        print('EPUBCheck OK',file.name)

def case(name,images,size=None,opts=(),failure=False,broken=False):
    src=p/(name+'.epub')
    make(src,images,size,broken)
    before=digest(src)
    inspect(src,len(images))
    for app,label in [(os.getenv('FOLIO_BASE'),'base'),(APP,'current')]:
        if not app: continue
        out=p/(name+'-'+label+'.epub')
        r=subprocess.run([app,'--epub',src,out,*opts],capture_output=True,text=True,timeout=150)
        assert digest(src)==before
        if failure and label=='current':
            assert r.returncode==1 and not out.exists(),r.stderr
            if not broken:
                assert '24000000' in r.stderr
                if size: assert str(size) in r.stderr
            print(name,label,len(images),src.stat().st_size,'rejected',r.stderr.strip())
            return
        assert not r.returncode,r.stderr
        targets=inspect(out,len(images),bool(opts))
        print(name,label,len(images),src.stat().st_size,out.stat().st_size,r.stderr.strip())
        if label=='current':
            assert out.stat().st_size<=24000000
            if name=='duplicates': assert len(set(targets))==1
            if not opts and src.stat().st_size<=24000000 and name!='alpha': assert digest(out)==before
            if opts: assert str(out.stat().st_size) in r.stderr
            again=p/(name+'-again.epub')
            subprocess.run([app,'--epub',out,again],check=True)
            assert digest(out)==digest(again)
            if name in ('cover','small','duplicates','alpha'): epubcheck(out)
            return out

def noise(seed,w,h):
    def chunk(t,d):
        return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d))
    rng=random.Random(seed)
    raw=b''.join(b'\0'+rng.randbytes(w*4) for _ in range(h))
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw,1))+chunk(b'IEND',b'')

if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as root:
        p=Path(root)
        tiny={'a.png':png()}
        case('small',tiny)
        for n in (23999999,24000000,24000001):
            case(str(n),tiny,n,failure=n>24000000)
        case('invalid',tiny,failure=True,broken=True)
        alpha=case('alpha',{'a.png':noise(0,1600,800)})
        with zipfile.ZipFile(alpha) as z:
            assert struct.unpack('>IIBB',z.read('a.png')[16:26])==(1200,600,8,6)
        raw=noise(1,1080,1080)
        case('duplicates',{f'a{i}.png':raw for i in range(6)})
        case('floor',{f'a{i}.png':noise(i,1080,1080) for i in range(6)},failure=True)
        images={}
        cover=p/'cover.png'
        cover.write_bytes(noise(42,1100,1100))
        while sum(map(len,images.values()))<20200000:
            i=len(images)
            a=p/'a.png'
            a.write_bytes(noise(i,1200,1200))
            b=p/f'b{i}.jpg'
            subprocess.run(['sips','-s','format','jpeg','-s','formatOptions','98',a,'--out',b],capture_output=True,check=True)
            images[b.name]=b.read_bytes()
        assert sum(map(len,images.values()))<23990000
        result=case('cover',images,opts=('--cover',cover))
        with zipfile.ZipFile(result) as z:
            changed=[n for n in images if images[n]!=z.read(n)]
            assert 0<len(changed)<len(images)
            print('JPEG changed',len(changed),'untouched',len(images)-len(changed))
            assert z.read(next(n for n in z.namelist() if n.startswith('folio-')))==cover.read_bytes()
        book=Books()
        book.setUp()
        try:
            for name,data in images.items(): (book.p/name).write_bytes(data)
            book.html(''.join(f'<img src="{name}" alt="image"/>' for name in images))
            for app in [os.getenv('FOLIO_BASE'),APP]:
                if not app: continue
                subprocess.run([app,'--convert',book.i,book.o,'--cover',cover],check=True)
                data,_,_=book.read()
                assert data['EPUB/chapter-0001.xhtml'].count(b'<img ')==len(images)
                print('HTML',app,len(images),book.i.stat().st_size+sum(map(len,images.values()))+cover.stat().st_size,book.o.stat().st_size)
            assert book.o.stat().st_size<=24000000
            epubcheck(book.o)
            # Reuse the same high-entropy images across explicit retry waves.
            book.html(''.join(f'<img src="{name}" alt="image"/>' for name in images)
                      + '<img src="https://host-0.invalid/manual" alt="retry">')
            result=subprocess.run([binary,book.i,book.p/'retry','3','online'],capture_output=True,check=True)
            assert sum(line.startswith(b'start manual ') and line.endswith(b'media.invalid')
                       for line in result.stdout.splitlines()) == 6, result.stdout
            for wave in range(1,4):
                saved=book.p/f'retry-{wave}.epub'
                with zipfile.ZipFile(saved) as z:
                    assert z.testzip() is None and saved.stat().st_size<=24000000
                    assert z.read('EPUB/chapter-0001.xhtml').count(b'<img ')==len(images)+(wave==3)
                    print('retry',wave,saved.stat().st_size)
            previous=digest(book.o)
            names=[f'opaque{i}.png' for i in range(6)]
            for i,name in enumerate(names): (book.p/name).write_bytes(noise(i,1080,1080))
            book.html(''.join(f'<img src="{name}" alt="image"/>' for name in names))
            html=digest(book.i)
            r=subprocess.run([APP,'--convert',book.i,book.o],capture_output=True,text=True)
            assert r.returncode==1 and '24000000' in r.stderr and digest(book.i)==html and digest(book.o)==previous
            print('HTML refused',len(names),book.i.stat().st_size+sum((book.p/n).stat().st_size for n in names),book.o.stat().st_size,r.stderr.strip())
        finally: book.doCleanups()
        for mode,key in [('cancel-budget',None),('offline','FOLIO_TEST_ENOSPC'),('offline','FOLIO_TEST_INVALID_ZIP')]:
            b=Books()
            b.setUp()
            try:
                b.html('<p>Atomic test<img src="рисунки/тест%201.png" alt="image"/></p>')
                previous=b.p/'out-1.epub'
                previous.write_bytes(b'previous')
                original=digest(b.i)
                env=dict(os.environ)
                if key: env[key]='1'
                r=subprocess.run(['build/FolioFixture',b.i,b.p/'out','1',mode],env=env,capture_output=True)
                assert r.returncode==(1 if key else 3),r.stderr
                assert digest(b.i)==original and previous.read_bytes()==b'previous' and not list(b.p.glob('.folio-*'))
                print(key or mode,b.i.stat().st_size,8,8,r.stderr.decode().strip())
            finally: b.doCleanups()
