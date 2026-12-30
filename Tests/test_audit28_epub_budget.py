"""Synthetic EPUB: literal CSS, typography/dedup and complete-archive budget."""
import base64, random, tempfile, subprocess, unittest, zipfile
from pathlib import Path
from xml.etree import ElementTree as ET
from test_budget import make, noise, epubcheck
from test_folio import APP, H, OPF, png
from webp_fixtures import WEBP


def files(path):
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None
        return {k:z.read(k) for k in z.namelist()}


def pack(path, data, exact=None):
    data=dict(data)
    if exact is not None: data['META-INF/pad.bin']=b''
    def write():
        with zipfile.ZipFile(path,'w') as z:
            for k,v in data.items(): z.writestr(k,v,compress_type=0 if k in ('mimetype','META-INF/pad.bin') else 8,compresslevel=9)
    write()
    if exact is not None:
        data['META-INF/pad.bin']=random.Random(28).randbytes(exact-path.stat().st_size)
        write()
        assert path.stat().st_size==exact


class EPubBudget(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory();self.addCleanup(tmp.cleanup);self.p=Path(tmp.name)
        self.src=self.p/'source.epub';self.out=self.p/'output.epub'
    def convert(self,src=None,dest=None,*args,ok=True):
        src=src or self.src;dest=dest or self.out
        before=src.read_bytes();p=subprocess.run([APP,'--epub',src,dest,*args],capture_output=True,timeout=100)
        self.assertEqual(p.returncode==0,ok,p.stderr.decode(errors='replace'))
        self.assertEqual(src.read_bytes(),before)
        self.assertEqual(dest.exists(),ok)
        return p.stderr.decode(errors='replace')
    def test_literal_css(self):
        make(self.src,{'art.webp':base64.b64decode(WEBP[(1201,True)])})
        d=files(self.src);d['book.opf']=d['book.opf'].replace(b'image/jpeg',b'image/webp')
        css='p { background-image: url(art.webp) }\np:before { content: "Fish & Chips" }\n/* intact */ h1 { color: red }'
        d['text.xhtml']=d['text.xhtml'].replace(b'</head>',('<style>'+css.replace('&','&amp;')+'</style></head>').encode());pack(self.src,d)
        self.convert(); result=files(self.out);chapter=ET.fromstring(result['text.xhtml']);style=chapter.find('.//'+H+'style').text
        new=chapter.find('.//'+H+'img').get('src');self.assertIn(new,result);self.assertNotEqual(new,'art.webp')
        self.assertEqual(style,css.replace('url(art.webp)',f'url("{new}")'));epubcheck(self.out)
    def test_dedup_with_prose_and_guard(self):
        raster=noise(28,1080,1080);make(self.src,{f'a{i}.png':raster for i in range(6)})
        d=files(self.src);d['text.xhtml']=d['text.xhtml'].replace(b'</body>',b'<p>First line.</p><p>Second line.</p></body>');pack(self.src,d)
        self.convert();result=files(self.out);chapter=ET.fromstring(result['text.xhtml'])
        targets=[i.get('src') for i in chapter.iter(H+'img')];self.assertEqual(len(targets),6);self.assertEqual(len(set(targets)),1)
        self.assertEqual(result[targets[0]],raster);self.assertLessEqual(self.out.stat().st_size,24000000)
        self.assertTrue(all('text-indent:1em' in p.get('style','') or 'folio-reflow-' in p.get('class','') for p in chapter.iter(H+'p')))
        self.assertEqual([p.text for p in chapter.iter(H+'p')],['First line.','Second line.']);epubcheck(self.out)
        # An author selector depending on the exact src must block unsafe merging.
        guarded=self.p/'guarded.epub';d['text.xhtml']=d['text.xhtml'].replace(b'</head>',b'<style>img[src="a5.png"] { border: 1px solid red }</style></head>');pack(guarded,d)
        self.convert(guarded,self.p/'guarded-out.epub',ok=False)
    def test_compact_retained_inline_important_warning(self):
        make(self.src,{})
        d=files(self.src)
        body=''.join(f'<p>Ordinary prose {i:03d}.</p><p style="margin-top:5px!important">Author block {i:03d}.</p>' for i in range(160)).encode()
        d['text.xhtml']=d['text.xhtml'].replace(b'</body>',body+b'</body>')
        for size,compact in ((23999000,False),(23999300,True)):
            with self.subTest(compact=compact):
                src=self.p/f'mixed-{size}.epub';out=self.p/f'mixed-{size}-out.epub'
                pack(src,d,exact=size);warning=self.convert(src,out)
                data=files(out);pars=list(ET.fromstring(data['text.xhtml']).iter(H+'p'))
                self.assertEqual(len(pars),320);self.assertLessEqual(out.stat().st_size,24000000)
                self.assertEqual('Original paragraph layout was kept' in warning,compact,warning)
                self.assertTrue(all('folio-reflow-' in p.get('class','') for p in pars[::2]))
                if compact:
                    self.assertTrue(all('style' not in p.attrib for p in pars[::2]))
                    # The normal paragraphs still carry exact linked geometry;
                    # the author !important paragraphs can't safely be changed.
                    self.assertTrue(all(p.get('style')=='margin-top:5px!important' and not p.get('class') for p in pars[1::2]))
                    stylesheet=next(v for k,v in data.items() if k.startswith('folio-reflow-') and k.endswith('.css'))
                    self.assertIn(b'text-indent: 1em',stylesheet)
                else:
                    self.assertTrue(all('text-indent:1em!important' in p.get('style','') for p in pars))
                self.assertEqual([p.text for p in pars[::2]],[f'Ordinary prose {i:03d}.' for i in range(160)])
                self.assertEqual([p.text for p in pars[1::2]],[f'Author block {i:03d}.' for i in range(160)])
                epubcheck(out)

    def test_layout_budget(self):
        make(self.src,{})
        d=files(self.src);d['text.xhtml']=d['text.xhtml'].replace(b'</body>',b'<p>First line.</p><p>Second line.</p></body>')
        for size in (23999900,24000000,24000001):
            with self.subTest(size=size):
                src=self.p/f'{size}.epub';out=self.p/f'{size}-out.epub';pack(src,d,exact=size)
                warning=self.convert(src,out,ok=size<=24000000)
                if size<=24000000:
                    self.assertLessEqual(out.stat().st_size,24000000)
                    self.assertEqual([p.text for p in ET.fromstring(files(out)['text.xhtml']).iter(H+'p')],['First line.','Second line.'])
                    # At exact budget no new mandatory edit is required. Any
                    # retained source typography has an explicit note.
                    if out.read_bytes()==src.read_bytes(): self.assertTrue('layout' in warning.lower() or 'epub.layoutBudgetFallback' in warning,warning)
                    epubcheck(out)
        # With deliberate cover assignment, the unstyled candidate must not
        # revert it. A modest amount of genuine room allows the mandatory edit.
        cover=self.p/'cover.png';cover.write_bytes(png());src=self.p/'cover-src.epub';out=self.p/'cover-out.epub';pack(src,d,exact=23999400)
        self.convert(src,out,'--cover',cover);data=files(out)
        item=ET.fromstring(data['book.opf']).find('.//'+OPF+'item[@properties="cover-image"]')
        self.assertIsNotNone(item);self.assertEqual(data[item.get('href')],cover.read_bytes());self.assertLessEqual(out.stat().st_size,24000000)
        epubcheck(out)

if __name__=='__main__':unittest.main()
