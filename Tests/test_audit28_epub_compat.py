"""Synthetic EPUB3 compatibility and EPUB2 NCX semantics, through native entry points."""
import base64, os, subprocess, tempfile, unittest, zipfile
from pathlib import Path
from urllib.parse import unquote
from xml.etree import ElementTree as ET
from test_audit28_epub_budget import files, pack
from test_budget import make, epubcheck
from test_folio import APP, H, OPF, N, png
from test_gallery import png as sized
from test_audit_metadata import synthetic
from test_recovery import bin as fixture_binary
from webp_fixtures import WEBP

class EPubCompat(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory();self.addCleanup(tmp.cleanup);self.p=Path(tmp.name)
        self.src=self.p/'source.epub';self.out=self.p/'output.epub'
    def call(self,src,dest,*args,ok=True):
        before=src.read_bytes();p=subprocess.run([APP,'--epub',src,dest,*args],capture_output=True,timeout=100)
        self.assertEqual(p.returncode==0,ok,p.stderr.decode(errors='replace'));self.assertEqual(src.read_bytes(),before)
        self.assertEqual(dest.exists(),ok)
        return p.stderr.decode(errors='replace')
    def test_metadata_record_and_text_attrs(self):
        make(self.src,{'art.png':png()});d=files(self.src)
        d['book.opf']=d['book.opf'].replace(b'</metadata>',b'<link rel="record" href="record.xml" media-type="application/xml"/></metadata>')
        d['record.xml']=b'<document xmlns="urn:test:record">Record payload</document>'
        d['text.xhtml']=d['text.xhtml'].replace(b'alt="0"',b'alt="CSS url(foo) example" title="CSS url(foo) example"');pack(self.src,d)
        self.call(self.src,self.out);self.assertEqual(files(self.out)['record.xml'],d['record.xml']);epubcheck(self.out)
        doc=ET.fromstring(files(self.out)['text.xhtml']);img=doc.find('.//'+H+'img')
        self.assertEqual(img.get('alt'),'CSS url(foo) example');self.assertEqual(img.get('title'),'CSS url(foo) example')
        # Same text is not a resource but an actual missing CSS URL still is.
        damaged=self.p/'missing.epub';d['text.xhtml']=d['text.xhtml'].replace(b'</head>',b'<style>p { background-image:url("missing.png") }</style></head>');pack(damaged,d)
        self.call(damaged,self.p/'missing-out.epub',ok=False)
        missing_record=self.p/'missing-record.epub';d['text.xhtml']=d['text.xhtml'].replace(b'<style>p { background-image:url("missing.png") }</style>',b'');del d['record.xml'];pack(missing_record,d)
        self.call(missing_record,self.p/'missing-record-out.epub',ok=False)
    def test_author_attribute_selectors(self):
        make(self.src,{});d=files(self.src)
        d['text.xhtml']=d['text.xhtml'].replace(b'</head>',b'<style>p[class="p1"] { font-style:italic } p[style] { color:blue }</style></head>').replace(b'</body>',b'<div><p class="p1">Italic A</p><p class="p1">Italic B</p></div><div><p>Normal A</p><p>Normal B</p></div></body>');pack(self.src,d)
        warning=self.call(self.src,self.out);x=ET.fromstring(files(self.out)['text.xhtml']);p=list(x.iter(H+'p'))
        self.assertEqual([v.get('class') for v in p[:2]],['p1','p1']);self.assertTrue(all('style' not in v.attrib for v in p));self.assertIn('layout',warning.lower())
        epubcheck(self.out)
    def test_srcset_and_image_set_string(self):
        make(self.src,{'art,large.webp':base64.b64decode(WEBP[(1201,True)]),'art.png':png()});d=files(self.src)
        d['book.opf']=d['book.opf'].replace(b'media-type="image/jpeg"',b'media-type="image/webp"',1)
        data_url='data:image/png;base64,'+base64.b64encode(png()).decode()
        original=f'art,large.webp 1x,  {data_url} 2x, art.png 3x'
        d['text.xhtml']=d['text.xhtml'].replace(b'alt="0"',f'alt="example" srcset="{original}"'.encode()).replace(b'</head>',b'<style>p { background-image: image-set("art,large.webp" 1x, url(art.png) 2x) }</style></head>');pack(self.src,d)
        self.call(self.src,self.out);f=files(self.out);x=ET.fromstring(f['text.xhtml']);img=x.find('.//'+H+'img');replacement=img.get('src')
        self.assertIn(unquote(replacement),f.keys());self.assertNotEqual(replacement,'art,large.webp');self.assertEqual(img.get('srcset'),original.replace('art,large.webp',replacement))
        css=x.find('.//'+H+'style').text;self.assertIn(replacement,css);self.assertIn('url(art.png)',css);self.assertNotIn('art,large.webp',css);epubcheck(self.out)
    def test_cover_wrappers(self):
        cover=self.p/'new.png';cover.write_bytes(sized(16,25));old=sized(10,15);alternate=sized(20,30)
        make(self.src,{'old.png':old,'alternate.png':alternate});base=files(self.src)
        base['book.opf']=base['book.opf'].replace(b'id="p0"',b'id="p0" properties="cover-image"').replace(b'</manifest>',b'<item id="front" href="front.xhtml" media-type="application/xhtml+xml"/></manifest>').replace(b'<spine>',b'<spine><itemref idref="front"/>')
        base['nav.xhtml']=base['nav.xhtml'].replace(b'</body>',b'<nav epub:type="landmarks"><ol><li><a epub:type="cover" href="front.xhtml">Cover</a></li></ol></nav></body>')
        options={
            'srcset':'<img alt="Cover" src="old.png" srcset="old.png 1x, alternate.png 2x"/>',
            'picture':'<picture><source media="(min-width:16px)" srcset="alternate.png" type="image/png"/><img alt="Cover" src="old.png"/></picture>',
            'svg':'<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 10 15"><title>Cover artwork</title><desc>Author caption</desc><image xlink:href="old.png" width="10" height="15"/></svg>',
            'landmark':'<img src="old.png" alt="Cover"/>',
            'complex':'<h1>Author title text stays</h1><img src="old.png" alt="Cover"/>',
        }
        for name,element in options.items():
            with self.subTest(name=name):
                d=dict(base)
                if name=='svg':d['book.opf']=d['book.opf'].replace(b'id="front"',b'id="front" properties="svg"')
                d['front.xhtml']=('<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Cover</title></head><body'+('' if name=='landmark' else ' epub:type="cover"')+'>'+element+'</body></html>').encode()
                src=self.p/(name+'.epub');out=self.p/(name+'-out.epub');pack(src,d)
                warning=self.call(src,out,'--cover',cover);f=files(out);op=ET.fromstring(f['book.opf']);target=op.find('.//'+OPF+'item[@properties="cover-image"]').get('href');self.assertEqual(f[target],cover.read_bytes())
                self.assertEqual(f['old.png'],old);self.assertEqual(f['alternate.png'],alternate);self.assertEqual(f['text.xhtml'],d['text.xhtml'])
                if name=='complex':self.assertEqual(f['front.xhtml'],d['front.xhtml']);self.assertTrue('title page' in warning.lower() or 'epub.coverWrapper' in warning);continue
                x=ET.fromstring(f['front.xhtml'])
                for e in x.iter():
                    for k,v in e.attrib.items():
                        if k.split('}')[-1] in ('src','srcset','href'):self.assertEqual(v,target)
                if name=='svg': self.assertEqual(x.find('.//{http://www.w3.org/2000/svg}title').text,'Cover artwork')
                self.assertNotIn('epub.coverWrapper',warning);epubcheck(out)
    @unittest.skipUnless(fixture_binary.is_file(),'native fixture not built')
    def test_ncx_title(self):
        synthetic(self.src,2);base=files(self.src)
        for label,title in [('same','Old Title'),('custom','Independent title')]:
            d=dict(base);d['toc.ncx']=d['toc.ncx'].replace(b'Old Title',title.encode());src=self.p/(label+'.epub');out=self.p/(label+'-out.epub');pack(src,d)
            before=src.read_bytes();p=subprocess.run([fixture_binary,src,out,'1','epub-edit-title'],capture_output=True,timeout=60)
            self.assertEqual(p.returncode,0,p.stderr);self.assertEqual(src.read_bytes(),before)
            x=ET.fromstring(files(out)['toc.ncx']);self.assertEqual(x.find(N+'docTitle/'+N+'text').text,'New title & story' if label=='same' else title)
            self.assertEqual(x.find('.//'+N+'navLabel/'+N+'text').text,'Test');epubcheck(out)

if __name__=='__main__':unittest.main()
