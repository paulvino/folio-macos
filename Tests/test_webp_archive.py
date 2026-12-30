"""Optimize imported WebP at the size boundary through the actual CLI."""
from test_folio import Books, ET, APP, OPF, H
from test_budget import make, epubcheck
from webp_fixtures import WEBP, ANIMATION
import zipfile, subprocess, base64, struct, posixpath

def main():
 b=Books();b.setUp()
 try:
  for (width,alpha),encoded in WEBP.items():
    raw=base64.b64decode(encoded);src=b.p/'source.epub';out=b.p/f'{width}-{alpha}.epub'
    make(src,{'art/illustration.webp':raw})
    with zipfile.ZipFile(src) as z: f={n:z.read(n) for n in z.namelist()}
    f['book.opf']=f['book.opf'].replace(b'media-type="image/jpeg"',b'media-type="image/webp" properties="cover-image"').replace(b'</metadata>',b'<meta name="cover" content="p0"/></metadata>').replace(b'</manifest>',b'<item id="css" href="style.css" media-type="text/css"/><item id="vector" href="art/vector.svg" media-type="image/svg+xml"/></manifest>')
    f['book.opf']=f['book.opf'].replace(b'id="c" href="text.xhtml" media-type="application/xhtml+xml"',b'id="c" href="text.xhtml" media-type="application/xhtml+xml" properties="svg"')
    f['text.xhtml']=f['text.xhtml'].replace(b'</head>',b'<link rel="stylesheet" href="style.css"/></head>').replace(b'</body>',b'<p style="background-image:url(art/illustration.webp)">Prose</p><picture><source type="image/webp" srcset="art/illustration.webp 1x, art/illustration.webp 2x"/><img src="art/illustration.webp" alt="picture"/></picture><img src="art/illustration.webp" alt="test" srcset="art/illustration.webp 1x, art/illustration.webp 2x"/><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1200 800"><image xlink:href="art/illustration.webp" width="1200" height="800"/></svg><img src="art/vector.svg" alt="vector"/></body>')
    f['style.css']=b'p {background-image:url("art/illustration.webp")} img[src], img[src^="art/"] {width:50%} /* img[src$=".webp"] {} */'
    f['art/vector.svg']=b'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1200 800"><image xlink:href="illustration.webp" width="1200" height="800"/></svg>'
    if width==1201 and alpha:
      from test_gallery import png
      f['art/Illustration.png']=png(15,9)
      f['art/illustration-folio-1.png/nested.png']=png(17,9)
      f['book.opf']=f['book.opf'].replace(b'</manifest>',b'<item id="collision" href="art/Illustration.png" media-type="image/png"/><item id="nested" href="art/illustration-folio-1.png/nested.png" media-type="image/png"/></manifest>')
    with zipfile.ZipFile(src,'w') as z:
      for n,d in f.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
    original=src.read_bytes()
    r=subprocess.run([APP,'--epub',src,out],capture_output=True,text=True,timeout=30)
    assert not r.returncode,(width,alpha,r.stderr)
    assert src.read_bytes()==original and out.stat().st_size<=24000000
    with zipfile.ZipFile(out) as z:
      assert z.testzip() is None
      opf=ET.fromstring(z.read('book.opf'));cover=opf.find('.//'+OPF+'item[@id="p0"]')
      path=cover.get('href');mime=cover.get('media-type')
      assert cover.get('properties')=='cover-image'
      assert path in z.namelist()
      raster=z.read(path)
      if width==1200: assert mime=='image/webp' and path.endswith('.webp') and raster==raw
      else:
        assert mime in ('image/png','image/jpeg') and path.endswith('.png' if mime=='image/png' else '.jpg')
        assert ('art/illustration.webp' not in z.namelist())
        if alpha:
          assert raster.startswith(b'\x89PNG') and raster[25]==6
          assert path.lower() not in ('art/illustration.png','art/illustration-folio-1.png') and z.read('art/Illustration.png')==f['art/Illustration.png']
          assert z.read('art/illustration-folio-1.png/nested.png')==f['art/illustration-folio-1.png/nested.png']
        else: assert raster.startswith(b'\xff\xd8')
        dest=b.p/path.rsplit('/',1)[1];dest.write_bytes(raster)
        info=subprocess.check_output(['sips','-g','pixelWidth','-g','pixelHeight',dest],text=True)
        assert 'pixelWidth: 1200' in info,info
      page=ET.fromstring(z.read('text.xhtml'))
      pics=[i.get('src') for i in page.iter(H+'img') if i.get('src')!='art/vector.svg']
      assert pics==[path,path,path]
      source=page.find('.//'+H+'source')
      assert source.get('type')==mime and source.get('srcset')==f'{path} 1x, {path} 2x'
      assert b'img[src], img[src^="art/"] {width:50%}' in z.read('style.css')
      assert path.encode() in z.read('style.css') and path in page.find('.//'+H+'p').get('style')
      assert page.find('.//{http://www.w3.org/2000/svg}image').get('{http://www.w3.org/1999/xlink}href')==path
      assert ET.fromstring(z.read('art/vector.svg')).find('.//{http://www.w3.org/2000/svg}image').get('{http://www.w3.org/1999/xlink}href')==posixpath.basename(path)
      assert page.find('.//'+H+'img[@alt="test"]').get('srcset')==f'{path} 1x, {path} 2x'
    epubcheck(out)
    repeat=b.p/f'repeat-{width}-{alpha}.epub';subprocess.run([APP,'--epub',out,repeat],check=True)
    assert repeat.read_bytes()==out.read_bytes()
  # These selectors genuinely change matching after the filename remap.
  # A non-destructive explicit refusal is better than silently changing layout.
  suffixes=[b'.webp',b'.png',b'\\2e webp']
  for index,extension in enumerate(suffixes):
    unsafe=dict(f);unsafe['style.css']+=b' img[src$="'+extension+b'"] {width:55%;margin:2em}'
    source=b.p/f'selector-{index}.epub';dest=b.p/f'selector-{index}-out.epub'
    with zipfile.ZipFile(source,'w') as z:
      for n,d in unsafe.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
    before=source.read_bytes()
    r=subprocess.run([APP,'--epub',source,dest],capture_output=True,text=True,timeout=30)
    assert r.returncode and 'references' in r.stderr and not dest.exists() and source.read_bytes()==before,r.stderr
  # CSS image-set may pair a URL with an explicit type() descriptor. Avoid
  # emitting a JPEG/PNG URL with a WebP descriptor we do not safely understand.
  hinted=dict(f)
  hinted['style.css']+=b' p.choice{background-image:image-set(url("art/illustration.webp") type("image/webp") 1x)}'
  source=b.p/'hinted.epub';dest=b.p/'hinted-out.epub'
  with zipfile.ZipFile(source,'w') as z:
    for n,d in hinted.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
  before=source.read_bytes()
  r=subprocess.run([APP,'--epub',source,dest],capture_output=True,text=True,timeout=30)
  assert r.returncode and 'references' in r.stderr and not dest.exists() and source.read_bytes()==before,r.stderr
  # The old picture source MIME cannot describe a mix of converted PNG and
  # retained WebP candidates. Do not silently drop either candidate.
  mixed=dict(f)
  mixed['art/small.webp']=base64.b64decode(WEBP[(1200,True)])
  mixed['book.opf']=mixed['book.opf'].replace(b'</manifest>',b'<item id="small" href="art/small.webp" media-type="image/webp"/></manifest>')
  mixed['text.xhtml']=mixed['text.xhtml'].replace(b'type="image/webp" srcset="art/illustration.webp 1x, art/illustration.webp 2x"',b'type="image/webp" srcset="art/illustration.webp 1x, art/small.webp 2x"')
  source=b.p/'mixed.epub';dest=b.p/'mixed-out.epub'
  with zipfile.ZipFile(source,'w') as z:
    for n,d in mixed.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
  before=source.read_bytes()
  r=subprocess.run([APP,'--epub',source,dest],capture_output=True,text=True,timeout=30)
  assert r.returncode and 'references' in r.stderr and not dest.exists() and source.read_bytes()==before,r.stderr
  # Unrecognized opaque entries may contain hidden references; a format-changing
  # rewrite must refuse safely rather than emitting a potentially broken archive.
  f['untyped.bin']=b'opaque private dependency'
  opaque=b.p/'opaque.epub'
  with zipfile.ZipFile(opaque,'w') as z:
    for n,d in f.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
  blocked=b.p/'blocked.epub'
  before=opaque.read_bytes()
  r=subprocess.run([APP,'--epub',opaque,blocked],capture_output=True,text=True,timeout=30)
  assert r.returncode and 'references' in r.stderr and not blocked.exists() and opaque.read_bytes()==before,r.stderr
  # Format change for an animated source preserves both frames, rather than flattening
  # an in-body image merely because it now has a PNG extension.
  motion=b.p/'motion.epub';motion_out=b.p/'motion-result.epub'
  make(motion,{'motion.webp':base64.b64decode(ANIMATION)})
  with zipfile.ZipFile(motion) as z: f={n:z.read(n) for n in z.namelist()}
  f['book.opf']=f['book.opf'].replace(b'media-type="image/jpeg"',b'media-type="image/webp"')
  with zipfile.ZipFile(motion,'w') as z:
    for n,d in f.items(): z.writestr(n,d,compress_type=0 if n=='mimetype' else 8)
  subprocess.run([APP,'--epub',motion,motion_out],check=True)
  with zipfile.ZipFile(motion_out) as z:
    op=ET.fromstring(z.read('book.opf'));item=op.find('.//'+OPF+'item[@id="p0"]')
    png=z.read(item.get('href'));assert item.get('media-type')=='image/png' and item.get('href').endswith('.png')
    w,h=struct.unpack_from('>II',png,16);assert w==1200 and abs(h-600)<=1,(w,h)
    assert b'acTL' in png and struct.unpack_from('>I',png,png.index(b'acTL')+4)[0]==2
  epubcheck(motion_out)
 finally:b.doCleanups()
 print('WebP 1200 and 1201, opaque + alpha, manifest/cover/XML/SVG/CSS/srcset, repeat PASS')
if __name__=='__main__':main()
