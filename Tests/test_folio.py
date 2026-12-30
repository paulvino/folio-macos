#!/usr/bin/env python3
"""Offline regression: invokes the installed app's executable and reads the actual ZIP/OPF/XHTML."""
import base64, json, os, pathlib, shutil, struct, subprocess, sys, tempfile, unittest, zipfile, zlib
import xml.etree.ElementTree as ET
from urllib.parse import unquote
ROOT=pathlib.Path(__file__).resolve().parents[1]
APP=pathlib.Path(os.environ.get("FOLIO_BINARY",str(ROOT/"dist/Folio.app/Contents/MacOS/Folio")))
OPF="{http://www.idpf.org/2007/opf}";H="{http://www.w3.org/1999/xhtml}";DC="{http://purl.org/dc/elements/1.1/}";N="{http://www.daisy.org/z3986/2005/ncx/}"
def png():
    def chunk(t,d):return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',2,2,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(b'\x00\x90\xb0\xd0'*0+b'\x00'+b'\x90\xb0\xd0'*2+b'\x00'+b'\x50\x70\x90'*2))+chunk(b'IEND',b'')
class Books(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.p=pathlib.Path(self.tmp.name)/"Книга";self.p.mkdir();self.i=self.p/"index.html";self.o=self.p/"book.epub"
        (self.p/"рисунки").mkdir();self.pic=self.p/"рисунки/тест 1.png";self.pic.write_bytes(png())
    def html(self,body,head='',chaptered=False,after=''):
        preface='<div id="preface"><h2 class="toc-heading">Preface</h2><p class="message"><a href="https://archiveofourown.org/works/123">Source</a></p><div class="meta"><h1>Книга</h1><div class="byline">by <a rel="author">Автор</a></div></div></div>'
        chapters=body if chaptered else '<h2 class="toc-heading">Книга</h2><div class="userstuff">'+body+'</div>'
        self.i.write_text('<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Пример</title>'+head+'</head><body>'+preface+'<div id="chapters" class="userstuff">'+chapters+'</div>'+after+'</body></html>')
    def runapp(self,*extra,ok=True):
        r=subprocess.run([APP,'--convert',self.i,self.o,*extra],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        self.assertEqual(r.returncode==0,ok,r.stderr);return r
    def test_output_path_and_aliases(self):
        self.html('<p>Первый.</p><p>Второй.</p>')
        self.i=self.i.rename(self.p/'Том.二 – Folio.html')
        original=self.i.read_bytes()
        self.o=self.i
        self.runapp(ok=False)
        self.o=self.i.with_suffix('.epub')
        os.link(self.i,self.o)
        self.runapp(ok=False)
        self.assertEqual(self.o.read_bytes(),original)
        self.o.unlink()
        self.o.symlink_to(self.i)
        self.runapp(ok=False)
        self.assertTrue(self.o.is_symlink())
        self.o.unlink()
        self.runapp('--title','Different')
        self.assertTrue(zipfile.is_zipfile(self.o))
        self.assertEqual(self.i.read_bytes(),original)
    def read(self):
        with zipfile.ZipFile(self.o) as z:
            self.assertIsNone(z.testzip());self.assertEqual(z.infolist()[0].filename,'mimetype');self.assertEqual(z.infolist()[0].compress_type,0);self.assertEqual(z.read('mimetype'),b'application/epub+zip')
            d={n:z.read(n) for n in z.namelist() if not n.endswith('/')}
        for n,b in d.items():
            if n.endswith(('.xml','.xhtml','.opf','.ncx')):ET.fromstring(b)
        op=ET.fromstring(d['EPUB/content.opf']);mf=op.find(OPF+"manifest");self.assertTrue(all('EPUB/'+m.attrib['href'] in d for m in mf))
        nav=ET.fromstring(d['EPUB/nav.xhtml']);toc,pages=nav.findall(H+'body/'+H+'nav')
        self.assertEqual(pages.get('{http://www.idpf.org/2007/ops}type'),'page-list')
        self.assertEqual(pages.get('hidden'),'hidden')
        manifest={m.get('id'):m.get('href') for m in mf}
        expected=[]
        for item in op.find(OPF+'spine'):
            file=manifest[item.get('idref')]
            if file=='cover.xhtml':continue
            doc=ET.fromstring(d['EPUB/'+file])
            ids=[e.get('id') for e in doc.iter() if e.get('id')]
            self.assertEqual(len(ids),len(set(ids)))
            marks=[e for e in doc.iter() if e.get('role')=='doc-pagebreak']
            self.assertTrue(marks)
            for e in marks:
                self.assertEqual(e.get('title'),str(len(expected)+1))
                expected.append((file+'#'+e.get('id'),e.get('title')))
        self.assertEqual([(a.get('href'),a.text) for a in pages.iter(H+'a')],expected)
        nav=toc
        aa=nav.findall('.//'+H+'a');nc=ET.fromstring(d['EPUB/toc.ncx']);self.assertEqual(len(aa),len(nc.findall('.//'+N+'navPoint')))
        for a in aa:
            file,_,frag=a.get("href").partition("#");page=ET.fromstring(d['EPUB/'+file])
            if frag:self.assertIn(unquote(frag),[e.get("id") for e in page.iter()])
        return d,op,nav
    def test_pagination(self):
        text='я'*1849+'😀'+'字'*3900+' & конец'
        self.html('<p id="folio-page-2">'+text.replace('&','&amp;')+'</p>')
        self.runapp()
        d,_,_=self.read()
        doc=ET.fromstring(d['EPUB/chapter-0001.xhtml'])
        p=doc.find(".//*[@id='folio-page-2']")
        self.assertEqual(''.join(p.itertext()),text)
        self.assertEqual(len(p.findall(H+'span')),3)
    def test_wip_download(self):
        self.html('<p>Unfinished chapter</p>')
        self.i.write_text(self.i.read_text().replace('<div class="meta">','<div class="meta"><dl><dt>Chapters:</dt><dd>1/?</dd></dl>'))
        self.assertIn('1/?', self.i.read_text())
        self.runapp()
        files, _, _ = self.read()
        self.assertIn(b'Unfinished chapter', files['EPUB/chapter-0001.xhtml'])
        self.assertNotIn('EPUB/chapter-0002.xhtml', files)

    def test_inline_pagination_and_terminal_apple_space(self):
        # HTML input may contain a source pagination anchor, unlike the new
        # synthetic Folio page list appended during conversion.
        self.html('<p id="a">The first traveller <em>arrived'
                  '<span epub:type="pagebreak" role="doc-pagebreak" id="source-page" title="42"></span>'
                  ' early.</em></p><p id="b">Another traveller followed.'
                  '<span class="Apple-converted-space">&#160;<br></span></p>'
                  '<p id="c">A planned break<span class="Apple-converted-space">&#160;<br></span> continues.</p>'
                  '<p id="d">A note <span role="doc-noteref" id="note"></span> remains.</p>'
                  '<p id="e">Visible <span role="doc-pagebreak" id="visible">42</span> label.</p>'
                  '<p id="f" style="text-align:center">Centered marker '
                  '<span role="doc-pagebreak" id="centerpage"></span>.</p>'
                  '<p id="g">A linked break<span class="Apple-converted-space">&#160;<br id="branchor"></span></p>')
        self.runapp()
        with zipfile.ZipFile(self.o) as z:
            doc=ET.fromstring(z.read('EPUB/chapter-0001.xhtml'))
        ps={p.get('id'):p for p in doc.findall('.//'+H+'p')}
        self.assertEqual([key for key,p in ps.items() if 'folio-prose' in p.get('class','').split()],['a','b'])
        mark=ps['a'].find(".//*[@id='source-page']")
        self.assertEqual(mark.get('{http://www.idpf.org/2007/ops}type'),'pagebreak')
        self.assertEqual(mark.get('role'),'doc-pagebreak')
        self.assertEqual(mark.get('title'),'42')
        self.assertEqual(''.join(ps['a'].itertext()),'The first traveller arrived early.')
        self.assertEqual(ps['b'].find(H+'span').text,'\xa0')
        self.assertIsNone(ps['b'].find('.//'+H+'br'))
        self.assertIsNotNone(ps['c'].find('.//'+H+'br'))
        self.assertIsNotNone(ps['g'].find(".//*[@id='branchor']"))
    def test_generated_pagination_keeps_prose_after_optimize(self):
        long='The station was covered in mist at sunrise. ' * 135
        self.html('<p id="long">'+long+'<em>Departure.</em></p><p>&#160;</p>'
                  '<p id="next">The small train departed.</p><p>&#160;</p>'
                  '<p id="last">The passengers waited.</p><p id="pause">~</p>'
                  '<p id="verse" class="verse">One line<br>Another line</p>'
                  '<blockquote><p id="quote">A separate quotation.</p></blockquote>')
        self.runapp()
        files,_,_=self.read()
        key='EPUB/chapter-0001.xhtml'
        doc=ET.fromstring(files[key])
        ps={p.get('id'):p for p in doc.findall('.//'+H+'p')}
        assert len(ps['long'].findall(".//*[@role='doc-pagebreak']"))>=2
        assert ''.join(ps['long'].itertext())==long+'Departure.'
        for uid in ('long','next','last'):
            assert 'folio-prose' in ps[uid].get('class','').split()
            assert 'text-indent:1em!important;margin-top:0!important;margin-bottom:0!important' in ps[uid].get('style','')
        assert len(doc.findall('.//'+H+'p'))==6
        for uid in ('pause','verse','quote'):
            assert 'folio-prose' not in ps[uid].get('class','').split()
        assert ps['pause'].text=='~' and ps['verse'].find(H+'br') is not None
        assert any(n.get('href')=='folio-reading.css' for n in doc.findall('.//'+H+'link'))
        assert b'p.folio-prose { text-indent: 1em; margin-top: 0; margin-bottom: 0;' in files['EPUB/folio-reading.css']
        source=self.o.read_bytes()
        dest=self.p/'optimized.epub'; again=self.p/'repeat.epub'
        subprocess.run([APP,'--epub',self.o,dest],check=True)
        self.assertEqual(self.o.read_bytes(),source)
        with zipfile.ZipFile(dest) as z:
            optimized=ET.fromstring(z.read(key))
            self.assertEqual(z.read('EPUB/nav.xhtml'),files['EPUB/nav.xhtml'])
            self.assertEqual(z.read('EPUB/toc.ncx'),files['EPUB/toc.ncx'])
            self.assertEqual(z.read('EPUB/folio-reading.css'),files['EPUB/folio-reading.css'])
        self.assertEqual(ET.tostring(doc),ET.tostring(optimized))
        subprocess.run([APP,'--epub',dest,again],check=True)
        self.assertEqual(dest.read_bytes(),again.read_bytes())
    def test_pagination_fragmented_text(self):
        # Fill through page 513 (preface is 1, chapter heading is five characters).
        prefix='я'*(512*1850-len('Книга'))
        self.html('<p>'+prefix+'</p>'+'<em>слово </em>'*1500+'<p>конец</p>')
        self.runapp()
        d,_,_=self.read()
        body=ET.fromstring(d['EPUB/chapter-0001.xhtml']).find(H+'body')
        pages={}
        def visit(node):
            if node.get('role')=='doc-pagebreak':
                pages[int(node.get('title'))]=[]
            if node.text:
                pages[next(reversed(pages))].append(node.text)
            for child in node:
                visit(child)
                if child.tail:
                    pages[next(reversed(pages))].append(child.tail)
        visit(body)
        chunks=[''.join(parts) for parts in pages.values()]
        self.assertEqual(''.join(chunks),'Книга'+prefix+'слово '*1500+'конец')
        self.assertEqual(len(''.join(pages[513])),1850)
        self.assertTrue(''.join(pages[514]).startswith('слово ' * 300))
        self.assertTrue(all(0<len(chunk)<=1930 for chunk in chunks))
    def test_pagination_short_lines(self):
        for html in ('<p>Да.</p>'*160, '<p>'+'<br>'.join(['Да.']*160)+'</p>'):
            with self.subTest(html=html[:12]):
                self.html(html)
                self.runapp()
                d,_,_=self.read()
                body=ET.fromstring(d['EPUB/chapter-0001.xhtml']).find(H+'body')
                self.assertEqual(''.join(body.itertext()),'Книга'+'Да.'*160)
                self.assertEqual(len(body.findall(".//*[@role='doc-pagebreak']")),4)
    def test_explicit_and_formatting_assets_metadata(self):
        (self.p/"css").mkdir();(self.p/"css/theme.css").write_text('@import "inner.css"; .a{font-weight:bold}')
        (self.p/"css/inner.css").write_text(".pic{background-image:url('../рисунки/тест%201.png')}")
        self.html('<nav id="toc"><ol><li><a href="#главное">Моя глава</a><ul><li><a href="#part">Подраздел</a></li></ul></li></ol></nav><h1 id="главное">Иной заголовок</h1><p id="part">Текст <strong>жирный</strong> <em>курсив</em></p><img src="рисунки/тест%201.png" alt="Рисунок"><table><tr><td>12</td></tr></table>','<link rel="stylesheet" href="css/theme.css">')
        self.runapp('--title','Проверка & тест','--author','Автор','--language','ru','--publisher','Дом')
        d,op,nav=self.read();self.assertEqual([x.text for x in nav.iter(H+'a')],['Preface','Книга']);self.assertEqual(op.find('.//'+DC+'title').text,'Проверка & тест');self.assertEqual(op.find('.//'+DC+'creator').text,'Автор')
        self.assertIn(self.pic.read_bytes(),d.values());self.assertIn(b'background-image:url("asset-',b''.join(v for k,v in d.items() if k.endswith('.css')))
        page=ET.fromstring(d['EPUB/chapter-0001.xhtml']);self.assertIsNotNone(page.find('.//'+H+'strong'));self.assertIsNotNone(page.find('.//'+H+'table'));self.assertFalse(any(x.get("properties")=="cover-image" for x in op.iter()))
    def test_skip_missing_images_preserve_text_and_ids(self):
        self.html('<p>Before<img alt=""><img src=" " id="x" alt="A &amp; B">'
                  '<img src="absent.png" alt="Missing"><img src="рисунки/тест%201.png">'
                  '<a href="#x">After</a></p>')
        result = self.runapp('--allow-placeholders')
        self.assertIn('usable source: 3', result.stderr)
        d, _, _ = self.read()
        root = ET.fromstring(d['EPUB/chapter-0001.xhtml'])
        self.assertEqual(len(list(root.iter(H+'img'))), 1)
        self.assertEqual(root.find(".//*[@id='x']").text, "A & B")
        self.assertIn('Missing', ''.join(root.itertext()))
        self.assertNotIn(b'folio-unavailable', d['EPUB/chapter-0001.xhtml'])

    def test_ao3_routes(self):
        self.html('<a href="/users/name">User</a><a href="/tags/X%20Y?q=1#test">Tag</a>'
                  '<a href="/works/123#here">Here</a><p id="here">Target</p>'
                  '<a href="/Users/private/file">Disk</a><a href="file:///tmp/file">File</a>'
                  '<a href="/users/../private">Traversal</a>')
        self.runapp()
        d, _, _ = self.read()
        links = {a.text:a.get('href') for a in ET.fromstring(d['EPUB/chapter-0001.xhtml']).iter(H+'a')}
        self.assertEqual(links, {'User':'https://archiveofourown.org/users/name',
            'Tag':'https://archiveofourown.org/tags/X%20Y?q=1#test','Here':'chapter-0001.xhtml#here',
            'Disk':None,'File':None,'Traversal':None})

    def test_automatic_cover_only_at_start(self):
        from test_gallery import png as portrait
        (self.p/'title.png').write_bytes(portrait(501,800))
        img = '<p> <img src="title.png"></p>'
        for body, expected in [(img+'Text', True), ('Text'+img, False), (img+img, False)]:
            self.html(body)
            self.runapp()
            d, op, _ = self.read()
            self.assertEqual('EPUB/cover.xhtml' in d, expected)
            self.assertEqual(len([i for i in op.iter() if i.get('properties')=='cover-image']), int(expected))
        self.html(img)
        self.runapp('--cover', self.pic)
        self.assertEqual(self.read()[0]['EPUB/cover.png'],self.pic.read_bytes())
        old = self.o.read_bytes()
        (self.p/'bad.avif').write_bytes(b'bad')
        self.runapp('--cover',self.p/'bad.avif',ok=False)
        self.assertEqual(old,self.o.read_bytes())

    def test_manual_cover(self):
        self.html('<h1>Глава</h1>');self.runapp('--cover',self.pic);d,op,nav=self.read();cv=[x for x in op.iter() if x.get("properties")=="cover-image"];self.assertEqual(len(cv),1);self.assertEqual(d["EPUB/"+cv[0].get('href')],self.pic.read_bytes())
    def test_existing_explicit_cover(self):
        self.html('<h1>Глава</h1>','<link rel="cover" href="рисунки/тест%201.png">');self.runapp();d,op,nav=self.read();self.assertTrue(any(x.get('properties')=='cover-image' for x in op.iter()))
    def test_cross_document_notes_and_embedded_image(self):
        image=base64.b64encode(png()).decode()
        self.html('<div class="meta group"><h2 class="heading">Первая</h2></div><div class="userstuff"><p id="text">One</p><a href="#%D1%81%D0%BD%D0%BE%D1%81%D0%BA%D0%B0">Next</a><img src="data:image/png;base64,'+image+'"></div><div class="meta group"><h2 class="heading">Вторая</h2></div><div class="userstuff"><p id="сноска"><a href="index.html#text">назад</a></p></div>',chaptered=True)
        self.runapp();d,op,nav=self.read();self.assertIn('EPUB/chapter-0002.xhtml',d);self.assertIn(b'chapter-0001.xhtml#text',d['EPUB/chapter-0002.xhtml']);self.assertIn(b'chapter-0002.xhtml#%D1%81',d['EPUB/chapter-0001.xhtml']);self.assertIn(png(),d.values())
    def test_atomic_error_missing_picture(self):
        self.html('<img src="нет.png">');self.o.write_bytes(b'old');self.runapp(ok=False);self.assertEqual(self.o.read_bytes(),b'old')
    def test_outside_and_missing_anchor(self):
        self.html('<img src="../private.png">');self.runapp(ok=False);self.assertFalse(self.o.exists());self.html('<a href="#orphan">link</a>');self.runapp(ok=False);self.assertFalse(self.o.exists())
    def test_ao3_35(self):
        parts=[]
        for i in range(1,36):
            parts.append(f'<div class="meta group"><h2 class="heading">Глава {i}</h2></div><div class="userstuff"><h3>Условная книга</h3><p id="line-{i}"><a href="#endnotes{i}">сноска</a></p></div><div class="meta" id="endnotes{i}"><h3>Chapter Notes</h3><a href="#line-{i}">Назад</a></div>')
        self.html(''.join(parts),chaptered=True,after='<div id="afterword"><h2 class="toc-heading">Afterword</h2><div class="meta"><p>Closing</p></div></div>')
        self.runapp();d,op,nav=self.read()
        self.assertEqual([a.text for a in nav.iter(H+'a')],['Preface']+[f'Глава {i}' for i in range(1,36)]+['Afterword'])
        self.assertIn(b'chapter-0035.xhtml#line-35',d['EPUB/chapter-0035.xhtml'])
    def test_self_contained_svg_css(self):
        svg=self.p/"picture.svg";self.html('<img alt="вектор" src="picture.svg">');svg.write_text('<svg xmlns="http://www.w3.org/2000/svg"><defs><linearGradient id="a"/></defs><style>.x{fill:url(#a)}</style><path class="x" d="M0 0h1"/></svg>')
        self.runapp();self.read();good=self.o.read_bytes()
        for bad in ['<style>.x{fill:url(https://example.invalid/x)}</style>','<animate attributeName="href" to="https://example.invalid/x"/>','<path style="fill:url(#a);stroke:url(other.svg)"/>','<?xml-stylesheet type="text/css" href="external.css"?>']:
            svg.write_text('<svg xmlns="http://www.w3.org/2000/svg">'+bad+'</svg>');self.runapp(ok=False);self.assertEqual(self.o.read_bytes(),good)
    def test_meta_cover_existing_body(self):
        self.html('<img id="front" alt="cover" src="рисунки/тест%201.png"><p>Книга</p>','<meta name="cover" content="#front">');self.runapp();d,op,nav=self.read();self.assertFalse('EPUB/cover.xhtml' in d);self.assertEqual(len([x for x in op.iter() if x.get('properties')=='cover-image']),1)
    def test_external_policy_offline_and_links(self):
        self.html('<p><a href="https://example.invalid/page?q=1">Обычная ссылка</a></p><img id="missing" src="https://example.invalid/illusion" align="center" width="600" alt="Рисунок">','<style>@import url("https://example.invalid/s.css") print; p{font-size:12px}</style>')
        self.runapp(ok=False);self.assertFalse(self.o.exists())
        r=self.runapp('--allow-placeholders');self.assertIn('Unavailable external resources: 1',r.stderr);self.assertIn('CSS import',r.stderr)
        d,op,nav=self.read();h=ET.fromstring(d['EPUB/chapter-0001.xhtml']);self.assertEqual(h.find('.//'+H+'a').get('href'),'https://example.invalid/page?q=1');span=h.find(".//*[@id='missing']");self.assertEqual(span.get('id'),'missing');self.assertIn('Image unavailable',span.text)
        self.assertNotIn(b's.css',d['EPUB/chapter-0001.xhtml'])
        self.html('<img alt="local" src="https://127.0.0.1/private">');self.runapp('--download-images','--allow-placeholders')
    def test_source_language_and_hidden_metadata(self):
        for attr, meta, expected in [('lang="fr-CA"','', 'fr-CA'), ('xml:lang="ru-RU"','', 'ru-RU'),
                ('lang="en"','<meta name="dc.language" content="pt-BR">','pt-BR'),
                ('lang="fr"','<meta name="dc.language" content="not a tag">','fr'),('','', 'und')]:
            with self.subTest(attr=attr,meta=meta):
                self.html('<p>Unchanged prose.</p>',meta+'<meta name="publisher" content="North"><meta name="description" content="A description">')
                self.i.write_text(self.i.read_text().replace('lang="en"',attr))
                self.runapp(); _,o,_=self.read()
                for key,value in [('language',expected),('publisher','North'),('description','A description')]:
                    self.assertEqual(o.findtext('.//'+DC+key),value)
    def test_generated_reading_labels_use_source_language(self):
        for attr,lang,ru in [('lang="en-GB"','en-GB',False),('xml:lang="ru-RU"','ru-RU',True),
                             ('lang="fr-CA"','fr-CA',False),('','und',False)]:
            with self.subTest(lang=lang):
                self.html('<p>Exact author text &amp; symbols.</p><img id="missing" src="https://example.invalid/raster" alt="Author supplied alt"/>',
                    after='<div id="afterword"><h2 class="toc-heading"> </h2><p>Unchanged ending.</p></div>')
                source=self.i.read_text().replace('lang="en"',attr).replace('>Preface<','> <')
                self.i.write_text(source)
                self.runapp('--allow-placeholders','--cover',str(self.pic))
                files,opf,toc=self.read()
                self.assertEqual(opf.findtext('.//'+DC+'language'),lang)
                nav=ET.fromstring(files['EPUB/nav.xhtml'])
                self.assertEqual(nav.findtext('.//'+H+'h1'),'Оглавление' if ru else 'Contents')
                self.assertEqual(nav.findtext('.//'+H+'h2'),'Страницы' if ru else 'Pages')
                self.assertEqual([a.text for a in toc.iter(H+'a')],
                    ['Предисловие' if ru else 'Preface','Книга','Послесловие' if ru else 'Afterword'])
                cover=ET.fromstring(files['EPUB/cover.xhtml'])
                self.assertEqual(cover.findtext('.//'+H+'title'),'Обложка' if ru else 'Cover')
                self.assertEqual(cover.find('.//'+H+'img').get('alt'),'Обложка' if ru else 'Cover')
                page=ET.fromstring(files['EPUB/chapter-0001.xhtml'])
                self.assertIn('Exact author text & symbols.',''.join(page.itertext()))
                self.assertEqual(page.find(".//*[@id='missing']").text,
                    '[Изображение недоступно №1 — Author supplied alt]' if ru else '[Image unavailable #1 — Author supplied alt]')

    def test_work_language_over_template(self):
        self.html('<p>Linguistic content unchanged.</p>')
        self.i.write_text(self.i.read_text().replace('<h1>Книга</h1>', '<h1>Книга</h1><dl><dt>Language:</dt><dd>Русский</dd></dl>'))
        self.runapp(); _,o,_=self.read()
        self.assertEqual(o.findtext('.//'+DC+'language'),'ru')
    def test_ao3_metadata_and_language_default(self):
        self.html('<div class="meta group"><h2 class="heading">Первая</h2></div><div class="userstuff"><p align="center">1</p><h3><a rel="author">Переводчик</a></h3></div>',chaptered=True)
        self.runapp();d,op,nav=self.read();self.assertEqual([x.text for x in nav.iter(H+'a')],['Preface','Первая']);self.assertEqual(op.find('.//'+DC+'title').text,'Книга');self.assertEqual(op.find('.//'+DC+'creator').text,'Автор');self.assertEqual(op.find('.//'+DC+'language').text,'en')
        self.assertIn(b'text-align:center;',d['EPUB/chapter-0001.xhtml']);self.assertNotIn(b'align=',d['EPUB/chapter-0001.xhtml'])
    def test_compact_prose(self):
        body = """<p align="justify">К полудню туман отступил от берега. На воде показалась первая лодка.</p>
        <p> </p><p style="margin:1em!important;text-indent:0!important">На корме лежал <em>синий</em> плащ. Рядом с ним стоял плетеный садок.</p>
        <br><br><p class="p3">Мы вышли на причал и стали ждать. С реки донесся короткий свисток.</p>
        <p>В маленьком окне зажегся свет. Я открыл <a href="#map">карту</a>.</p>
        <p align="center">* * *</p><h3 id="map">Северная бухта</h3>
        <p class="verse">Вечер у воды<br>Тень на камне</p><p>Раз<br>Два</p>
        <blockquote><p>Цитата</p></blockquote><ol><li><p>Список</p></li></ol>
        <table><tr><td><p>Таблица</p></td></tr></table>
        <p><img alt="Схема" src="рисунки/тест%201.png"/></p><p class="caption">Подпись</p>
        <p class="footnote">Сноска</p><p><code>let x = 1</code></p>
        <p>Здесь кончается путь.</p><p>&nbsp;</p><p>Наутро мы вернулись.</p>"""
        self.html(body, '<style>#chapters .userstuff p.p3 {margin:1em;text-indent:0}</style>')
        self.runapp('--language','ru')
        d,op,nav=self.read()
        root=ET.fromstring(d['EPUB/chapter-0001.xhtml'])
        ps=list(root.iter(H+'p'))
        self.assertEqual(len(ps),17)
        self.assertIn('text-indent:1em!important;margin-top:0!important;margin-bottom:0!important',ps[1].get('style'))
        self.assertEqual([i for i,p in enumerate(ps) if 'folio-prose' in p.get('class','').split()],[0,1,2,3,14,16])
        self.assertEqual(len(list(root.iter(H+'br'))),2)
        self.assertEqual([a.get('href').split('#')[-1] for a in root.iter(H+'a')],['map'])
        self.assertIn('EPUB/'+next(root.iter(H+'img')).get('src'),d)
        self.assertEqual(op.find('.//'+DC+'title').text,'Книга')
        self.assertEqual(op.find('.//'+DC+'creator').text,'Автор')
        self.assertIn('Книга',[x.text for x in nav.iter(H+'a')])
        self.assertEqual(''.join(''.join(root.find(H+'body').itertext()).split()),'Книга'+''.join(''.join(ET.fromstring(
            '<div>'+body.replace('&nbsp;', ' ').replace('<br>','<br/>')+'</div>').itertext()).split()))
        if os.getenv('FOLIO_SAMPLE'):
            shutil.copyfile(self.o, os.environ['FOLIO_SAMPLE'])
    def test_nested_chapter_reflow(self):
        shutil.copyfile(ROOT / "Tests/paragraph-reflow.html", self.i)
        self.runapp()
        files, _, _ = self.read()
        root = ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        block = root.find(".//*[@id='pier']/..")
        paragraphs = block.findall(H + 'p')
        self.assertEqual(len(paragraphs), 7)  # five prose, one pause, one verse
        for index in (0, 1, 2, 3, 5):
            self.assertIn('text-indent:1em!important;margin-top:0!important;margin-bottom:0!important', paragraphs[index].get('style', ''))
        self.assertFalse(''.join(paragraphs[4].itertext()).strip())
        self.assertEqual(paragraphs[6].get('class'), 'verse')
        self.assertIsNotNone(paragraphs[6].find(H + 'br'))
        self.assertIsNone(block.find(H + 'blockquote/' + H + 'p').get('style'))
        for tag in ('em', 'a', 'hr', 'ul', 'img', 'figcaption'):
            self.assertIsNotNone(block.find('.//' + H + tag))
        self.assertTrue(block.find('.//' + H + 'a').get('href').endswith('#pier'))

    def test_aligned_spacers_in_modern_chapter(self):
        gap = '<p align="justify">&nbsp;</p>'
        self.html(gap.join(('<p>North quay.</p>', '<p>East pier.</p>', '<p>West bank.</p>'))
                  + '<hr><p>High water.</p>' + gap + '<p>Low water.</p>')
        self.runapp()
        files, _, _ = self.read()
        root = ET.fromstring(files['EPUB/chapter-0001.xhtml'])
        paragraphs = list(root.iter(H + 'p'))
        self.assertEqual([''.join(p.itertext()).strip() for p in paragraphs],
                         ['North quay.', 'East pier.', 'West bank.', 'High water.', '', 'Low water.'])

    def test_wider_scene_pause(self):
        spacer = '<p align="justify">&nbsp;</p>'
        for counts, expected in [([1, 1, 3, 1, 1], [0, 0, 1, 0, 0]),
                                 ([2, 2, 2, 2, 2], [0, 0, 0, 0, 0])]:
            with self.subTest(counts=counts):
                self.html('<p>Start.</p>' + ''.join(spacer * n + '<p>Next.</p>' for n in counts))
                self.runapp()
                files, _, _ = self.read()
                root = ET.fromstring(files['EPUB/chapter-0001.xhtml'])
                found = []
                count = 0
                for p in root.iter(H + 'p'):
                    if ''.join(p.itertext()).strip():
                        found.append(count)
                        count = 0
                    else:
                        count += 1
                self.assertEqual(found, [0] + expected)

    def test_reading_typography_has_no_opt_out(self):
        self.html('<p><strong>Текст</strong></p><blockquote class="userstuff">Примечание</blockquote>','<style>#chapters,.userstuff{font-family:"Nimbus Roman No9 L","Times New Roman",serif;padding:1em}</style>')
        self.runapp();d,op,nav=self.read();css=d["EPUB/folio-reading.css"]
        for rule in (b'text-indent: 1em', b'margin-top: 0 !important', b'margin-bottom: 0 !important', b'font-family: inherit', b'page-break-after: avoid', b'white-space: pre-wrap'):
            self.assertIn(rule, css)
        self.assertNotIn(b'url(', css)
        self.assertIn(b'max-width: 100%', d['EPUB/folio-base.css'])
        html=d['EPUB/chapter-0001.xhtml'];self.assertIn(b'folio-reading folio-ao3',html);self.assertIn(b'<strong>',html)
        self.runapp('--source-typography',ok=False)
    def test_numbered_local_image_replacements(self):
        folder=self.p/'local_images';folder.mkdir();(folder/'2.png').write_bytes(png())
        self.html('<img alt="first" src="https://example.invalid/a"><img alt="second" src="https://example.invalid/b">')
        r=self.runapp('--local-images',folder,'--allow-placeholders');self.assertIn('Image #1',r.stderr);self.assertNotIn('Image #2',r.stderr)
        d,op,nav=self.read();self.assertIn(png(),d.values());self.assertNotIn(b'example.invalid',d['EPUB/chapter-0001.xhtml'])
    def test_large_png_and_jpeg_optimization(self):
        import random
        rng=random.Random(44);w,h=2160,1440
        def chunk(t,d):return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
        src=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(b''.join(b'\x00'+rng.randbytes(w*4) for _ in range(h)),1))+chunk(b'IEND',b'')
        large=self.p/'large.png';large.write_bytes(src)
        jpg=self.p/'large.jpg';subprocess.run(['/usr/bin/sips','-s','format','jpeg','-s','formatOptions','100',large,'--out',jpg],check=True,capture_output=True)
        self.html('<img src="large.png" alt="Photo"><img src="large.jpg" alt="Photo">')
        self.runapp('--cover',large);d,op,nav=self.read()
        out=d['EPUB/asset-00001.png'];cw,ch,_,alpha=struct.unpack('>IIBB',out[16:26]);self.assertEqual(alpha,6);self.assertLess(len(out),len(src));self.assertLessEqual(max(cw,ch),1200);self.assertAlmostEqual(cw/ch,w/h,places=2)
        designated=[i.get('href') for i in op.iter(OPF+'item') if i.get('properties')=='cover-image']
        self.assertEqual(len(designated),1)
        out=d['EPUB/'+designated[0]];cw,ch,_,alpha=struct.unpack('>IIBB',out[16:26]);self.assertEqual(alpha,6);self.assertLess(len(out),len(src));self.assertLessEqual(max(cw,ch),1200)
        out=d['EPUB/asset-00002.jpg'];self.assertTrue(out.startswith(b'\xff\xd8'));self.assertLess(len(out),jpg.stat().st_size)
        self.runapp('--cover',jpg);d,op,nav=self.read()
        designated=[i.get('href') for i in op.iter(OPF+'item') if i.get('properties')=='cover-image']
        self.assertEqual(len(designated),1)
        self.assertTrue(d['EPUB/'+designated[0]].startswith(b'\xff\xd8'));self.assertLess(len(d['EPUB/'+designated[0]]),jpg.stat().st_size)
    def test_reject_generic_saved_web_and_corrupt_local(self):
        self.i.write_text('<html><head><title>Saved</title></head><body><div id="workskin"><div id="chapters"><p>Not a download</p></div></div></body></html>')
        self.o.write_bytes(b'old');r=self.runapp('--download-images',ok=False);self.assertIn('HTML',r.stderr);self.assertEqual(self.o.read_bytes(),b'old')
        self.pic.write_bytes(png()[:31]);self.html('<img src="рисунки/тест%201.png" alt="damage">')
        r=self.runapp(ok=False);self.assertIn('Damaged image',r.stderr);self.assertEqual(self.o.read_bytes(),b'old')
    def test_link_to_stripped_element_is_not_silently_emitted(self):
        self.html('<a href="#dead">invalid target</a><script id="dead"></script>')
        self.runapp(ok=False)
if __name__=='__main__':unittest.main(verbosity=2)
