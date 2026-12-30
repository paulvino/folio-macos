"""Numbered local substitutes describe the source, not a particular cover choice."""
from test_folio import Books, ET, H, OPF
from test_gallery import png
from test_recovery import bin as fixture_binary
import subprocess

def verify():
    b=Books(); b.setUp()
    try:
        folder=b.p/'local'; folder.mkdir()
        images=[png(i+10,9) for i in range(3)]
        for i,data in enumerate(images,1): (folder/f'{i}.png').write_bytes(data)
        cover='https://images.invalid/c'
        (b.p/'cover.txt').write_text('not a picture')
        (b.p/'broken.png').write_bytes(b'not an image')
        meta=f'<meta name="cover" content="{cover}">'
        link=f'<link rel="cover" href="{cover}">'
        heads=[meta,link,'<link rel="cover" href="cover.txt">'+meta,
               '<link rel="cover" href="absent.png">'+meta,'<link rel="cover" href="broken.png">'+meta,
               '<link rel="cover" href="cover.txt"><link rel="cover" href="absent.png">'+link]
        for head in heads:
            for shared in [False,True]:
                # A non-cover image occurs before a possible in-body copy of the metadata cover.
                sources=['https://images.invalid/a']+([cover] if shared else [])+['https://images.invalid/b']
                b.html(''.join(f'<p>Figure {i}<img src="{u}" alt="illustration"></p>'
                               for i,u in enumerate(sources)),head)
                for manual in [False,True,False]:
                    output=b.runapp('--allow-placeholders','--local-images',str(folder),*(['--cover',str(b.pic)] if manual else []))
                    assert ('Use the numbers from the report in this version' in output.stderr)==manual,output.stderr
                    files,opf,_=b.read()
                    page=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
                    body=[files['EPUB/'+el.attrib['src']] for el in page.iter(H+'img')]
                    expected=[images[1]]+([images[0]] if shared else [])+[images[2]]
                    assert body==expected, (head, shared, manual, [images.index(x)+1 if x in images else '?' for x in body])
                    designated=[i.get('href') for i in opf.iter(OPF+'item') if i.get('properties')=='cover-image']
                    assert len(designated)==1 and files['EPUB/'+designated[0]]==(b.pic.read_bytes() if manual else images[0])
        # Gallery, disk and source on the same prepared job. A permanently missing
        # body image can be retried repeatedly, but never changes other pictures' slots.
        b.html('<img src="https://images.invalid/a"><img src="https://images.invalid/missing">'
               '<img src="https://images.invalid/b">','<link rel="cover" href="absent.png">'+meta)
        (folder/'3.png').rename(folder/'4.png')
        (b.p/'disk.png').write_bytes(b.pic.read_bytes())
        r=subprocess.run([fixture_binary,b.i,b.p/'cycle','3','slot-cycle'],capture_output=True,text=True,timeout=22)
        assert not r.returncode,r.stderr
        for n in range(1,4):
            assert [l for l in r.stderr.splitlines() if l.startswith(f'missing {n}')] == [f'missing {n} 3']*3,r.stderr
            b.o=b.p/f'cycle-{n}.epub'
            files,_,_=b.read()
            doc=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
            assert [files['EPUB/'+el.attrib['src']] for el in doc.iter(H+'img')] == [images[1],images[2]]
        assert not any('start a ' in l or 'start b ' in l or 'start c ' in l for l in r.stdout.splitlines()),r.stdout
        for shared in (False,True):
            b.html('<p>Chapter<img src="https://images.invalid/a"></p>' +
                   (f'<p><img src="{cover}"></p>' if shared else ''),f'<link rel="cover" href="{cover}">')
            r=subprocess.run([fixture_binary,b.i,b.p/'disk','1','slot-disk'],capture_output=True,text=True,timeout=12)
            assert not r.returncode,r.stderr
            assert r.stdout.count('start c 1 media.invalid')==int(shared),r.stdout
        # Semantic body cover selected late must keep its early ordinal, even
        # when skipped by disk cover, and a distinct metadata fallback stays reserved.
        b.html('<img src="https://images.invalid/a"><img role="doc-cover" src="https://images.invalid/semantic">',meta)
        (folder/'3.png').write_bytes(images[2])
        for manual in (False,True):
            b.o=b.p/'semantic.epub'
            b.runapp('--allow-placeholders','--local-images',str(folder),*(['--cover',str(b.pic)] if manual else []))
            files,_,_=b.read()
            doc=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
            assert [files['EPUB/'+el.attrib['src']] for el in doc.iter(H+'img')] == [images[2],images[0]]
        # A local declaration that looks supported but is unreadable cannot hide the
        # actual remote fallback until after the network phase has already finished.
        b.html('<p>Body</p>','<link rel="cover" href="absent.png">'+meta)
        r=subprocess.run([fixture_binary,b.i,b.p/'fallback','1','online'],capture_output=True,text=True,timeout=12)
        assert not r.returncode and 'start c 1 media.invalid' in r.stdout,(r.stdout,r.stderr)
        # Reserved inactive candidate between cover and body: do not fall back
        # to a different numbered file from an older report. Warn and use #3.
        b.o=b.p/'gap.epub'
        b.html('<img src="https://images.invalid/a">',link+'<meta name="cover" content="https://images.invalid/unused">')
        r=b.runapp('--local-images',str(folder))
        files,_,_=b.read()
        doc=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        assert [files['EPUB/'+el.attrib['src']] for el in doc.iter(H+'img')] == [images[2]]
        assert 'Use the numbers from the report in this version' in r.stderr
        # Sparse malformed, locally declared cover. Decode must not bypass the
        # 450 MiB hard guard during gallery planning, even with placeholders.
        huge=b.p/'oversized.png'
        with huge.open('wb') as f: f.truncate(450*1024*1024+1)
        b.html('<p>Unchanged prose</p>','<link rel="cover" href="oversized.png">')
        r=subprocess.run([fixture_binary,b.i,b.p/'oversized','1','gallery'],capture_output=True,text=True,timeout=12)
        assert r.returncode and '450' in r.stderr,r.stderr
        assert not (b.p/'oversized-1.epub').exists()
        # A manual override does not need to touch the oversized unused file.
        b.o=b.p/'manual-safe.epub'
        b.runapp('--allow-placeholders','--cover',str(b.pic))
        assert b.o.is_file()
        # Normalized anchor IDs must not break explicit cover references.
        # Also test their percent-encoded form and a colliding literal % ID.
        for reference in ("#cover art", "#cover%20art", "cover art"):
            b.o=b.p/'anchor-cover.epub'
            b.html('<p>Before <img src="https://images.invalid/a"></p>'
                   '<img id="cover art" src="https://images.invalid/actual_cover">'
                   '<img id="cover%20art" src="https://images.invalid/other">'
                   f'<a href="#cover%20art">Cover link</a>',
                   f'<meta name="cover" content="{reference}">')
            for manual in (False,True,False):
                b.runapp('--allow-placeholders','--local-images',str(folder),*(['--cover',str(b.pic)] if manual else []))
                files,opf,_=b.read()
                page=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
                body=[files['EPUB/'+el.attrib['src']] for el in page.iter(H+'img')]
                assert body == [images[1],images[0],images[2]],(reference,manual)
                designated=[i.get('href') for i in opf.iter(OPF+'item') if i.get('properties')=='cover-image']
                assert len(designated)==1 and files['EPUB/'+designated[0]]==(b.pic.read_bytes() if manual else images[0]),(reference,manual)
        # A generated ID is not a real source target. Do not select by accidental collision.
        b.o=b.p/'generated-collision.epub'
        b.html('<p>Before</p><img id="cover art" src="рисунки/тест%201.png">',
               '<meta name="cover" content="#folio-anchor-1">')
        b.runapp('--allow-placeholders')
        _,opf,_=b.read()
        assert not any(i.get('properties')=='cover-image' for i in opf.iter(OPF+'item'))
    finally: b.doCleanups()
    print('Stable source slots: link/meta, disk/source cover changes, shared chapter art verified.')

if __name__=='__main__': verify()
