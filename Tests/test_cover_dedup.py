"""Near-cap illustration reuse and exact source reuse in an already valid EPUB."""
from test_folio import Books, ET, APP, H, OPF
from test_budget import make, noise, epubcheck
from test_recovery import bin as fixture_binary
import zipfile, subprocess

def refs(z,package,chapter):
    op=ET.fromstring(z.read(package))
    prefix=package.rsplit('/',1)[0]+'/' if '/' in package else ''
    cover=[prefix+i.get('href') for i in op.iter(OPF+'item') if i.get('properties')=='cover-image']
    assert len(cover)==1
    imgs=[prefix+i.get('src') for i in ET.fromstring(z.read(chapter)).iter(H+'img')]
    return cover[0],imgs

def main():
    b=Books();b.setUp()
    try:
        # Five distinct 1080×1080 lossless images nearly fill the true 24 MB budget.
        # Neither image identity nor output quality depends on where a cover was picked.
        sources={f'{i}.png':noise(i,1080,1080) for i in range(5)}
        for path,data in sources.items():(b.p/path).write_bytes(data)
        b.html(''.join(f'<p>Figure {i}<img src="{name}"></p>' for i,name in enumerate(sources)))
        b.runapp('--cover',b.p/'0.png')
        with zipfile.ZipFile(b.o) as z:
            cover,imgs=refs(z,'EPUB/content.opf','EPUB/chapter-0001.xhtml')
            assert cover==imgs[0] and len(set(imgs))==5 and len([n for n in z.namelist() if n.endswith('.png')])==5
            assert [z.read(n) for n in imgs]==list(sources.values())
        assert b.o.stat().st_size<=24000000
        print('Disk cover ZIP bytes:', b.o.stat().st_size)
        epubcheck(b.o)
        gallery=b.p/'gallery'
        r=subprocess.run([fixture_binary,b.i,gallery,'1','gallery'],capture_output=True,text=True,timeout=35)
        assert not r.returncode,r.stderr
        with zipfile.ZipFile(str(gallery)+'-1.epub') as z:
            cover,imgs=refs(z,'EPUB/content.opf','EPUB/chapter-0001.xhtml')
            assert cover in imgs and len([n for n in z.namelist() if n.endswith('.png')])==5
            assert [z.read(n) for n in imgs]==list(sources.values())
        gallery_path=b.p/'gallery-1.epub'
        print('Gallery cover ZIP bytes:',gallery_path.stat().st_size)
        epubcheck(gallery_path)
        # Imported EPUB's image must be identified before the cover is resized,
        # since the existing body will be resized by the same budget pipeline.
        src=b.p/'original.epub';large=noise(91,1300,800)
        (b.p/'large.png').write_bytes(large);make(src,{'art.png':large})
        dest=b.p/'imported.epub'
        r=subprocess.run([APP,'--epub',src,dest,'--cover',b.p/'large.png'],capture_output=True,text=True,timeout=35)
        assert not r.returncode,r.stderr
        with zipfile.ZipFile(dest) as z:
            cover,imgs=refs(z,'book.opf','text.xhtml')
            assert imgs==[cover] and len([n for n in z.namelist() if n.endswith('.png')])==1
            assert len(z.read(cover))<len(large) and dest.stat().st_size<=24000000
        epubcheck(dest)
    finally:b.doCleanups()
    print('Near-cap external/gallery and imported raster designation reuse PASS')

if __name__=='__main__':main()
