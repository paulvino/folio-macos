"""Public, synthetic book-integrity regressions; exercise the shipping command-line entry points."""
import os
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from urllib.parse import unquote
from xml.etree import ElementTree as ET

from test_budget import make
from test_recovery import bin as fixture_binary
import test_folio
from test_folio import APP, H, N

def epubcheck(path):
    if os.environ.get('EPUBCHECK_JAR'):
        r=subprocess.run([os.environ.get('JAVA','java'), '-jar',os.environ['EPUBCHECK_JAR'],str(path)],
                         stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
        if r.returncode:
            raise AssertionError(r.stdout)


class ParserRegressions(unittest.TestCase):
    def setUp(self):
        self.book=test_folio.Books()
        self.book.setUp()
        self.addCleanup(self.book.doCleanups)

    def test_incomplete_html_is_never_reported_as_success(self):
        b=self.book
        for depth in (2,252,253,300):
            with self.subTest(depth=depth):
                b.o=b.p/f'{depth}.epub'
                b.html('<p>FIRST MARKER</p>'+'<div>'*depth+'<p>MIDDLE MARKER</p>'+'</div>'*depth+'<p>LAST MARKER</p>')
                r=subprocess.run([APP,'--convert',b.i,b.o],capture_output=True,text=True)
                if r.returncode:
                    self.assertGreater(depth,252,r.stderr)
                    self.assertFalse(b.o.exists())
                    self.assertIn('entire HTML',r.stderr)
                    b.o.write_bytes(b'ORIGINAL DESTINATION')
                    retry=subprocess.run([APP,'--convert',b.i,b.o],capture_output=True)
                    self.assertNotEqual(retry.returncode,0)
                    self.assertEqual(b.o.read_bytes(),b'ORIGINAL DESTINATION')
                    if fixture_binary.is_file():
                        for mode in ('metadata-only','gallery'):
                            result=subprocess.run([fixture_binary,b.i,b.p/'preview','1',mode],capture_output=True)
                            self.assertNotEqual(result.returncode,0)
                            self.assertIn(b'entire HTML',result.stderr)

                else:
                    d,_,_=b.read()
                    s=''.join(ET.fromstring(d['EPUB/chapter-0001.xhtml']).itertext())
                    for marker in ('FIRST MARKER','MIDDLE MARKER','LAST MARKER'):
                        self.assertIn(marker,s)
        b.o=b.p/'recover.epub'
        b.html('<p>Recovered one<p>Recovered two<p>Recovered three')
        b.runapp()
        d,_,_=b.read()
        s=''.join(ET.fromstring(d['EPUB/chapter-0001.xhtml']).itertext())
        for marker in ('Recovered one','Recovered two','Recovered three'):
            self.assertIn(marker,s)

    def test_labels_and_cross_chapter_links(self):
        b=self.book
        b.html('<div id="chapter-1"><h2>One</h2><div class="userstuff">'
               '<a href="#a%20b">to target</a><a href="#named%20target">to named</a>'
               '</div></div><div id="chapter-2"><h2>Two</h2><div class="userstuff">'
               '<p id="a-b">Keep this existing id</p><p id="folio-anchor-1">Reserved</p><p id="a b">Target paragraph</p>'
               '<a name="named target">Legacy target</a><p id="a b">Later duplicate</p><i id="">Empty id</i></div></div>',chaptered=True,
               after='<div id="afterword"><h2 class="toc-heading"> </h2><p>Actual end</p></div>')
        b.i.write_text(b.i.read_text().replace('>Preface<','>   <'))
        b.runapp()
        files,_,toc=b.read()
        for a in toc.iter(H+'a'):
            self.assertTrue(''.join(a.itertext()).strip(),a.attrib)
        for t in ET.fromstring(files['EPUB/toc.ncx']).iter(N+'text'):
            self.assertTrue(''.join(t.itertext()).strip())
        one=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        two=ET.fromstring(files['EPUB/chapter-0002.xhtml'])
        ids=[n.get('id') for n in two.iter() if n.get('id') is not None]
        self.assertEqual(len(ids),len(set(ids)))
        self.assertNotIn('',ids)
        self.assertIsNotNone(two.find(".//*[@id='folio-anchor-1']"))
        self.assertIsNotNone(two.find(".//*[@id='a-b']"))
        self.assertEqual(len(list(one.iter(H+'a'))),2)
        for e,label in zip(one.iter(H+'a'),('Target paragraph','Legacy target')):
            file,frag=e.get('href').split('#')
            self.assertEqual(file,'chapter-0002.xhtml')
            target=next(n for n in two.iter() if n.get('id')==unquote(frag))
            self.assertFalse(any(c.isspace() for c in target.get('id')))
            self.assertIn(label,''.join(target.itertext()))
        epubcheck(b.o)

    def test_rewritten_id_preserves_shared_css_selectors(self):
        b=self.book
        theme=b.p/'theme.css'
        theme.write_text(r"""/* #a\ b remains just a comment */
#a\ b {color:#010203; white-space:pre-wrap; text-align:center}
@media screen { p[id="a b"] { color:#030405 } p:not(#a\20 b) {color:#000}}
#folio-anchor-1 { color:#123456 }
.x::before { content:"#a\\ b" }
""")
        b.html('<div id="chapter-1"><h2>One</h2><div class="userstuff">'
               '<p id="a b">Target alpha</p><a href="#a%20b">to target</a>'
               '</div></div><div id="chapter-2"><h2>Two</h2><div class="userstuff">'
               '<p id="a b">Target beta</p><p id="folio-anchor-1">Reserved</p>'
               '<a href="#a%20b">to target</a></div></div>',chaptered=True,
               head='<link rel="stylesheet" href="theme.css">')
        b.runapp()
        files,_,_=b.read()
        out_css=next(v.decode() for k,v in files.items() if k.startswith('EPUB/asset-') and k.endswith('.css'))
        normalized=[]
        for i in (1,2):
            chapter=ET.fromstring(files[f'EPUB/chapter-{i:04}.xhtml'])
            target=next(p for p in chapter.iter(H+'p') if ''.join(p.itertext()).startswith('Target'))
            uid=target.get('id'); normalized.append(uid)
            self.assertNotEqual(uid,'folio-anchor-1')
            self.assertEqual(next(chapter.iter(H+'a')).get('href').split('#')[-1],uid)
        self.assertEqual(normalized[0],normalized[1])
        uid=normalized[0]
        self.assertIn('#'+uid+' {color:#010203; white-space:pre-wrap; text-align:center}',out_css)
        self.assertIn('p[id="'+uid+'"]',out_css)
        self.assertIn('p:not(#'+uid+')',out_css)
        self.assertIn('#folio-anchor-1 { color:#123456 }',out_css)
        self.assertIn(r'/* #a\ b remains just a comment */',out_css)
        self.assertIn(r'content:"#a\\ b"',out_css)
        epubcheck(b.o)

    def test_rewritten_id_keeps_output_safe_when_selector_ambiguous(self):
        b=self.book
        b.html('<p id="a b">Target one</p><p id="a b">Target two</p>',
               head=r'<style>p#a\ b{text-align:center}</style>')
        r=b.runapp(ok=False)
        self.assertIn('CSS',r.stderr)
        self.assertFalse(b.o.exists())
        b.html('<p id="a b">Target one</p><p id="a b">Target two</p>',
               head=r'<style>p{color:#010203} .p::before{content:"#a\\ b"}</style>')
        b.runapp()
        files,_,_=b.read()
        chapter=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        targets=[p.get('id') for p in chapter.iter(H+'p') if ''.join(p.itertext()).startswith('Target')]
        self.assertEqual(len(set(targets)),2)
        epubcheck(b.o)

    def test_rewritten_id_keeps_unaffected_attribute_selectors_and_refuses_affected_wildcards(self):
        b=self.book
        b.html('<p id="a b">Target</p><p id="a&#160;b">Original non-ASCII space</p>',
               head='<style>p[id^="unrelated"],[data-id="a b"] {color:#010203}</style>')
        b.runapp()
        files,_,_=b.read()
        chapter=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        self.assertIsNotNone(chapter.find(".//*[@id='a\u00a0b']"))
        css=chapter.find('./'+H+'head/'+H+'style').text
        self.assertIn('p[id^="unrelated"],[data-id="a b"] {color:#010203}',css)
        epubcheck(b.o)
        original=b.o.read_bytes()
        for css in ('[id^="a "]{color:red}', '[id|="folio"]{color:red}', '[id="A B" i]{color:red}'):
            with self.subTest(css=css):
                b.html('<p id="a b">Target remains safe</p>',head='<style>'+css+'</style>')
                r=b.runapp(ok=False)
                self.assertIn('CSS',r.stderr)
                self.assertEqual(b.o.read_bytes(),original)

    def test_missing_image_under_mac_path_alias(self):
        b=self.book
        # Darwin uses both /tmp and /private/var/folders/… aliases.
        roots=[Path('/tmp')]
        scratch=Path(tempfile.gettempdir()).resolve()
        if str(scratch).startswith('/private/var/'):
            roots.append(Path(str(scratch)[len('/private'):]))
        for source_root in roots:
            with tempfile.TemporaryDirectory(dir=source_root) as td:
                b.i=Path(td)/'book.html'
                b.html('<p>Keep this prose.</p><img src="missing-folder/absent.png" alt="Unavailable">')
                for n,path in enumerate((b.i,b.i.resolve())):
                    with self.subTest(path=path):
                        out=b.p/f'alias{n}.epub'
                        r=subprocess.run([APP,'--convert',path,out,'--allow-placeholders'],capture_output=True,text=True)
                        self.assertEqual(r.returncode,0,r.stderr)
                        with zipfile.ZipFile(out) as z:
                            self.assertIn(b'Keep this prose.',z.read('EPUB/chapter-0001.xhtml'))

    def test_css_literal_and_reference_in_html(self):
        b=self.book
        b.html('<p>Text</p>',head='<style>/* @import "absent.css"; */ '
               '.x::before{content:"url(missing.png)"} .p{background:url("рисунки/тест%201.png")}</style>')
        b.runapp()
        files,_,_=b.read()
        chapter=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        css=chapter.find('./'+H+'head/'+H+'style').text
        self.assertIn('content:"url(missing.png)"',css)
        self.assertIn('background:url("asset-',css)
        self.assertIn(b.pic.read_bytes(),files.values())
        epubcheck(b.o)

    def test_css_imports_and_escaped_resource(self):
        b=self.book
        theme=b.p/'theme.css'
        theme.write_text(r".p{background:url(рисунки/тест\20 1.png)}")
        b.html('<p>Text</p>',head=r"""<style>/* @import "ignored.css"; */
@import "theme.css" print;
.x::before{content:'say "url(ignored.png)"'}
</style>""")
        b.runapp()
        files,_,_=b.read()
        out_css=next(v for k,v in files.items() if k.startswith('EPUB/asset-') and k.endswith('.css'))
        self.assertIn(b'background:url("asset-',out_css)
        self.assertIn(b.pic.read_bytes(),files.values())
        css=ET.fromstring(files['EPUB/chapter-0001.xhtml']).find('./'+H+'head/'+H+'style').text
        self.assertIn('") print;',css)
        epubcheck(b.o)

    def test_css_literal_and_reference_in_epub(self):
        b=self.book
        make(b.p/'base.epub',{})
        with zipfile.ZipFile(b.p/'base.epub') as z: data={n:z.read(n) for n in z.namelist()}
        data['book.opf']=data['book.opf'].replace(b'</manifest>',b'<item id="style" href="style.css" media-type="text/css"/></manifest>')
        data['text.xhtml']=data['text.xhtml'].replace(b'</head>',b'<link rel="stylesheet" href="style.css"/></head>')
        data['book.opf']=data['book.opf'].replace(b'</manifest>',b'<item id="extra" href="theme.css" media-type="text/css"/></manifest>')
        data['theme.css']=b'p{color:gray}'
        cases=[
            ('/* @import "old.css"; url(gone.png) */ p{color:gray}',True),
            ('p::before{content:"url(fake.png)"}',True),
            ('p{background:url(real-missing.png)}',False),
            ('@import "theme.css" print;',True),
            ('@import "real-missing.css" print;',False),
            (r'p{background:u\72 l(real-missing.png)}',False),
        ]
        for n,(css,ok) in enumerate(cases):
            data['style.css']=css.encode()
            src=b.p/f'source{n}.epub'
            out=b.p/f'result{n}.epub'
            with zipfile.ZipFile(src,'w') as z:
                for k,v in data.items():z.writestr(k,v,compress_type=0 if k=='mimetype' else 8)
            r=subprocess.run([APP,'--epub',src,out],capture_output=True,text=True)
            with self.subTest(css=css):
                self.assertEqual(r.returncode==0,ok,r.stderr)
                if ok:
                    with zipfile.ZipFile(out) as z:self.assertEqual(z.read('style.css'),css.encode())
                    epubcheck(out)

if __name__=='__main__':unittest.main()
