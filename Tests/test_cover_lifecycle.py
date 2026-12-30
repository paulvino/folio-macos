"""Actual CLI regression: Folio cover designation/page stay synchronized across edits."""
from test_folio import Books, ET, H, OPF, APP
from test_gallery import png
import subprocess, zipfile

def read(path):
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None
        files={n:z.read(n) for n in z.namelist() if not n.endswith('/')}
    opf=ET.fromstring(files['EPUB/content.opf'])
    cv=[i.get('href') for i in opf.iter(OPF+'item') if i.get('properties')=='cover-image']
    wrapper=ET.fromstring(files['EPUB/cover.xhtml']).find('.//'+H+'img').get('src')
    return files,opf,cv,wrapper

def main():
    b=Books();b.setUp()
    try:
        # Distinct rasters, even when physically tiny. Shared art must never disappear.
        a,bfile,c=[b.p/f'{n}.png' for n in 'abc']
        for n,p in enumerate((a,bfile,c)):p.write_bytes(png(12+n,18))
        def edit(src,target,*opts):
            r=subprocess.run([APP,'--epub',src,target,*opts],capture_output=True,text=True,timeout=35)
            assert not r.returncode,r.stderr
        for shared in (False,True):
            b.o=b.p/f'initial-{shared}.epub'
            b.html('<p>Before</p><img src="a.png">' if shared else '<p>Ordinary prose</p>')
            b.runapp('--cover',a)
            first,opf,cv,wrapper=read(b.o)
            assert first['EPUB/'+cv[0]]==a.read_bytes() and wrapper==cv[0]
            text=first['EPUB/chapter-0001.xhtml']
            old=b.p/f'none-{shared}.epub';edit(b.o,old,'--no-cover')
            no,opf,cv,wrapper=read(old)
            assert cv==[] and no['EPUB/'+wrapper]==a.read_bytes()
            # Reassign after removal, then replace again. The old independently
            # generated cover file can go only if no real content points to it.
            for dest,new in [('replace-b',bfile),('replace-c',c)]:
                target=b.p/f'{dest}-{shared}.epub';edit(old,target,'--cover',new)
                data,opf,cv,wrapper=read(target)
                assert len(cv)==1 and wrapper==cv[0],(cv,wrapper)
                assert data['EPUB/'+cv[0]]==new.read_bytes()
                assert data['EPUB/chapter-0001.xhtml']==text
                raster=[v for n,v in data.items() if n.endswith(('.png','.jpg'))]
                assert len(raster)==1+shared,[(n,len(v)) for n,v in data.items() if n.endswith(('.jpg','.png'))]
                if shared: assert a.read_bytes() in raster
                old=target
            target=b.p/f'direct-{shared}.epub';edit(b.o,target,'--cover',bfile)
            data,opf,cv,wrapper=read(target)
            assert len(cv)==1 and wrapper==cv[0] and data['EPUB/'+cv[0]]==bfile.read_bytes()
        # Actual CSS reference and opaque foreign resource both prevent retirement.
        b.o=b.p/'css-source.epub'
        b.html('<p>Unchanged prose</p>')
        b.runapp('--cover',a)
        initial,_,_,oldwrapper=read(b.o)
        for label in ('css','title-page','opaque'):
            source=b.p/(label+'-source.epub')
            modified=initial.copy()
            if label=='css':
                modified['EPUB/folio-reading.css']+=f'\np.banner{{background-image:url({oldwrapper})}}'.encode()
            elif label=='title-page':
                modified['EPUB/cover.xhtml']=modified['EPUB/cover.xhtml'].replace(b'<img ',b'<h1>Author title illustration</h1><img ')
            else:
                modified['META-INF/foreign.bin']=b'opaque unknown reference'
            with zipfile.ZipFile(source,'w') as z:
                for n,d in modified.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
            dest=b.p/(label+'-result.epub')
            edit(source,dest,'--cover',bfile)
            files,_,cv,wrapper=read(dest)
            assert files['EPUB/'+oldwrapper]==a.read_bytes(),label
            if label=='title-page':
                assert files['EPUB/cover.xhtml']==modified['EPUB/cover.xhtml'] and wrapper==oldwrapper
            else:
                assert wrapper==cv[0]
        # Removing a cover from an imported EPUB without a cover wrapper must
        # retire Folio's prior generated image while original author assets stay.
        from test_budget import make
        imported=b.p/'imported-original.epub';make(imported,{})
        original=imported.read_bytes()
        src=imported
        for n,raster in enumerate((a,bfile,c)):
            assigned=b.p/f'assign-{n}.epub';edit(src,assigned,'--cover',raster)
            with zipfile.ZipFile(assigned) as z:
                assert len([name for name in z.namelist() if name.endswith(('.png','.jpg'))])==1
            unassigned=b.p/f'unassign-{n}.epub';edit(assigned,unassigned,'--no-cover')
            with zipfile.ZipFile(unassigned) as z:
                opf=ET.fromstring(z.read('book.opf'))
                assert not any(i.get('properties')=='cover-image' for i in opf.iter(OPF+'item'))
                assert not any(name.endswith(('.png','.jpg')) for name in z.namelist())
            repeat=b.p/f'unchanged-{n}.epub';edit(unassigned,repeat)
            assert repeat.read_bytes()==unassigned.read_bytes()
            src=repeat
        assert imported.read_bytes()==original
    finally:b.doCleanups()
    print('Cover A -> none -> B -> C, direct replace, and shared art preservation PASS')

if __name__=='__main__':main()
