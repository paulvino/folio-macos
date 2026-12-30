"""Offline regression for Kindle image resizing, format changes and lazy image URLs."""
import random, struct, unittest, zlib, os, subprocess
from pathlib import Path
import test_folio

def rgb(w,h):
    rng=random.Random(9)
    def chunk(t,data):
        return struct.pack('>I',len(data))+t+data+struct.pack('>I',zlib.crc32(t+data))
    raw=b''.join(b'\0'+rng.getrandbits(w*24).to_bytes(w*3,'big') for _ in range(h))
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))
            +chunk(b'IDAT',zlib.compress(raw,1))+chunk(b'IEND',b''))

class Images(unittest.TestCase):
    def setUp(self):
        self.b=test_folio.Books()
        self.b.setUp()
        self.addCleanup(self.b.doCleanups)

    def test_compress_and_deduplicate(self):
        b=self.b
        raw=rgb(1800,1200)
        for file in ('a.png','b.png'):(b.p/file).write_bytes(raw)
        b.html('<p><img src="a.png" alt="1"><img src="b.png" alt="2"></p>')
        b.runapp('--cover',b.p/'a.png')
        files,opf,_=b.read()
        self.assertEqual(len([s for s in files if 'asset-' in s]),1)
        self.assertEqual(files['EPUB/chapter-0001.xhtml'].count(b'asset-00001.jpg'),2)
        cover=[i.get('href') for i in opf.iter(test_folio.OPF+'item') if i.get('properties')=='cover-image']
        self.assertEqual(cover,['asset-00001.jpg'])
        for name in ('asset-00001.jpg',cover[0]):
            data=files['EPUB/'+name]
            self.assertTrue(data.startswith(b'\xff\xd8'))
            self.assertLess(len(data),len(raw)//3)
            self.assertIn(name.encode(),files['EPUB/content.opf'])
        self.assertNotIn(b'image/png',files['EPUB/content.opf'])
        self.assertEqual(raw,(b.p/'a.png').read_bytes())

    def test_lazy_and_variants(self):
        b=self.b
        (b.p/'medium.png').write_bytes(test_folio.png())
        b.html('<p><img data-original="medium.png"><img srcset="big.png 3000w, medium.png 1200w, small.png 300w"><img data-srcset="small.png 1x, medium.png 2x"><img src="data:image/gif;base64,R0lGODlhAQAB" data-src="medium.png"></p>')
        b.runapp()
        files,_,_=b.read()
        ch=files['EPUB/chapter-0001.xhtml']
        self.assertEqual(ch.count(b'asset-00001.png'),4)
        self.assertNotIn(b'data-src',ch)

    def test_small_file_large_dimensions(self):
        from test_gallery import png
        b=self.b
        raw=png(3000,4000)
        self.assertLess(len(raw),48*1024)
        file=b.p/'flat.png'
        file.write_bytes(raw)
        b.html('<img src="flat.png">')
        b.runapp('--cover',file)
        files,opf,_=b.read()
        cover=[i.get('href') for i in opf.iter(test_folio.OPF+'item') if i.get('properties')=='cover-image']
        self.assertEqual(len(cover),1)
        source=next(n for n in files if n.startswith('EPUB/asset-00001.') and n.endswith(('.png','.jpg')))
        for name in (source,'EPUB/'+cover[0]):
            out=b.p/name.split('/')[-1]
            out.write_bytes(files[name])
            info=subprocess.check_output(['sips','-g','pixelWidth','-g','pixelHeight',out],text=True)
            self.assertIn('pixelWidth: 900',info)
            self.assertIn('pixelHeight: 1200',info)

    def test_animated_png(self):
        b=self.b
        w,h=1600,800
        def chunk(t,data):
            return struct.pack('>I',len(data))+t+data+struct.pack('>I',zlib.crc32(t+data))
        def frame(seq):
            return chunk(b'fcTL',struct.pack('>IIIIIHHBB',seq,w,h,0,0,1,5,0,0))
        def bits(c):
            return zlib.compress((b'\0'+bytes(c)*w)*h)
        data=(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))
              +chunk(b'acTL',struct.pack('>II',2,3))+frame(0)+chunk(b'IDAT',bits([240,80,40,255]))
              +frame(1)+chunk(b'fdAT',struct.pack('>I',2)+bits([20,140,220,128]))+chunk(b'IEND',b''))
        (b.p/'a.png').write_bytes(data)
        b.html('<img src="a.png">')
        b.runapp()
        files,_,_=b.read()
        out=files['EPUB/asset-00001.png']
        self.assertEqual(struct.unpack_from('>II',out,16),(1200,600))
        self.assertEqual(struct.unpack_from('>II',out,out.index(b'acTL')+4),(2,3))
        self.assertEqual(out.count(b'fcTL'),2)

    def test_long_strip(self):
        b=self.b
        (b.p/'strip.png').write_bytes(rgb(900,3600))
        b.html('<p><img src="strip.png"></p>')
        b.runapp()
        files,_,_=b.read()
        p=b.p/'out.jpg'
        p.write_bytes(files['EPUB/asset-00001.jpg'])
        info=subprocess.check_output(['sips','-g','pixelWidth','-g','pixelHeight',p],text=True)
        self.assertIn('pixelWidth: 300',info)
        self.assertIn('pixelHeight: 1200',info)

if __name__=='__main__':unittest.main(verbosity=2)
