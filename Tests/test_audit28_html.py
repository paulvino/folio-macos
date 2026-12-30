"""Public synthetic regressions for the second build-27 HTML audit."""
import base64, os, subprocess, unittest, zipfile
from xml.etree import ElementTree as ET
import test_folio as hf
from test_recovery import bin as fixture_binary

def check_epub(path):
    if not os.environ.get('EPUBCHECK_JAR'):
        return
    r=subprocess.run([os.environ.get('JAVA','java'),'-jar',os.environ['EPUBCHECK_JAR'],str(path),'--failonwarnings'],
                     capture_output=True,text=True,timeout=60)
    if r.returncode:
        raise AssertionError(r.stdout+r.stderr)

def doc(files, name='chapter-0001.xhtml'):
    return ET.fromstring(files['EPUB/'+name])

def data(files, image):
    return files['EPUB/'+image.get('src')]

class HTMLAudit(unittest.TestCase):
    def setUp(self):
        self.b=hf.Books();self.b.setUp();self.addCleanup(self.b.doCleanups)
    def converted(self, body, head='', **kw):
        b=self.b;b.html(body,head,**kw);b.runapp();files,_,_=b.read()
        return files,doc(files)

    def test_legacy_dimensions_padding_and_body_style(self):
        b=self.b
        files,root=self.converted('<div><style media="all">p{color:#4588aa}</style><p>First line</p></div>'
            '<img src="рисунки/тест%201.png" width="100%" height="auto" border="0" alt="Triangle">'
            '<table border="1" cellpadding="4" cellspacing="2" width="100%"><tr>'
            '<th scope="col" id="column">Label</th><td bgcolor="#eeffee" width="40%" valign="top" headers="column">Value</td>'
            '</tr></table><p>End line</p>')
        img=root.find('.//'+hf.H+'img')
        self.assertIsNone(img.get('width'));self.assertIsNone(img.get('height'));self.assertIsNone(img.get('border'))
        for declaration in ('width:100%','height:auto','border:0px solid'):
            self.assertIn(declaration,img.get('style'))
        table=root.find('.//'+hf.H+'table');td=root.find('.//'+hf.H+'td')
        for declaration in ('border:1px solid','border-spacing:2px','width:100%'):
            self.assertIn(declaration,table.get('style'))
        for declaration in ('padding:4px','width:40%','background-color:#eeffee','vertical-align:top'):
            self.assertIn(declaration,td.get('style'))
        self.assertEqual(td.get('headers'),'column')
        self.assertFalse(root.findall('.//'+hf.H+'body//'+hf.H+'style'))
        self.assertIn('p{color:#4588aa}', ''.join(s.text or '' for s in root.find(hf.H+'head').findall(hf.H+'style')))
        self.assertIn('LabelValue', ''.join(table.itertext()))
        check_epub(b.o)

    def test_idrefs_and_author_styles_across_chapters(self):
        b=self.b
        body=('<div id="chapter-1"><h2>One</h2><div class="userstuff">'
              '<style>.p1 {color:#315d9c}</style><p class="p1" id="cross" aria-labelledby="local label" aria-describedby="description" '
              'aria-controls="nonlocal absent">Narrative</p><p id="local">Local label</p>'
              '<p id="imgref" aria-labelledby="picturelabel containerlabel customlabel">Named image</p></div></div>'
              '<div id="chapter-2"><h2>Two</h2><div class="userstuff">'
              '<p id="label">Remote label</p><p id="description">Remote description &amp; text</p><p id="nonlocal">Other paragraph</p>'
              '<p class="p1">Second styled paragraph</p>'
              '<img id="picturelabel" alt="A painted terracotta arch" src="рисунки/тест%201.png">'
              '<div id="containerlabel"><p>One block</p><p>Another <em>block</em></p></div>'
              '<p id="customlabel" aria-label="Custom label">Source paragraph</p></div></div>')
        files,root=self.converted(body,chaptered=True)
        cross=root.find(".//*[@id='cross']")
        local,*copied=cross.get('aria-labelledby').split()
        self.assertEqual(local,'local');self.assertEqual(len(copied),1)
        label=root.find(".//*[@id='%s']"%copied[0]);self.assertEqual(label.text,'Remote label');self.assertEqual(label.get('hidden'),'hidden')
        desc=root.find(".//*[@id='%s']"%cross.get('aria-describedby'));self.assertEqual(desc.text,'Remote description & text')
        self.assertIsNone(cross.get('aria-controls'))
        imgref=root.find(".//*[@id='imgref']")
        values=[root.find(".//*[@id='%s']"%uid).text for uid in imgref.get('aria-labelledby').split()]
        self.assertEqual(values,['A painted terracotta arch','One block Another block','Custom label'])
        other=doc(files,'chapter-0002.xhtml')
        self.assertEqual(other.find(".//*[@id='label']").text,'Remote label')
        for r in (root,other):
            self.assertTrue(any('.p1 {color:#315d9c}' in (s.text or '') for s in r.find(hf.H+'head').findall(hf.H+'style')))
            self.assertFalse(r.findall('.//'+hf.H+'body//'+hf.H+'style'))
        check_epub(b.o)
        # A true local orphan remains a strict failure, not a web fallback.
        b.html('<p><a href="#missing">lost</a></p>');previous=b.o.read_bytes()
        b.runapp(ok=False);self.assertEqual(previous,b.o.read_bytes())

    def test_large_ordinary_chapter(self):
        b=self.b;count=95000
        # The B27 inline geometry pushed these 1.8-MB input bytes beyond the
        # 12-MiB XML parser cap. Assert content, order, and compact class CSS.
        body=''.join(f'<p>Line {i:05d}.</p>' for i in range(count))
        files,root=self.converted(body)
        paras=root.findall('.//'+hf.H+'p')
        self.assertEqual(len(paras),count)
        self.assertEqual([''.join(p.itertext()) for p in paras],[f'Line {i:05d}.' for i in range(count)])
        self.assertTrue(all('folio-prose' in p.get('class','').split() for p in paras))
        self.assertTrue(all(p.get('style') is None for p in paras))
        self.assertLess(len(files['EPUB/chapter-0001.xhtml']),12*1024*1024)
        self.assertIn(b'p.folio-prose { text-indent: 1em;',files['EPUB/folio-reading.css'])
        self.assertLess(b.o.stat().st_size,24000000)
        check_epub(b.o)

    def test_class_collision_selectors_and_horizontal_margins(self):
        b=self.b
        css='.folio-prose {display:none} p[class="p1"]{font-style:italic} .p2{margin-left:2em;margin-right:3em}'
        files,root=self.converted('<p id="first">First prose</p><p id="exact" class="p1">Exact class selector</p>'
             '<p id="side" class="p2" style="margin-left:4em">Left margin kept</p>'
             '<p id="verse">Author verse marker</p><p id="end" style="text-align: end">Author alignment</p>',
             '<style>'+css+'</style>')
        p={e.get('id'):e for e in root.findall('.//'+hf.H+'p')}
        marker=p['first'].get('class')
        self.assertNotEqual(marker,'folio-prose');self.assertTrue(marker.startswith('folio-prose-'))
        self.assertEqual(p['exact'].get('class'),'p1')
        self.assertIn('text-indent:1em!important',p['exact'].get('style'))
        self.assertIn('margin-left:4em',p['side'].get('style'))
        self.assertNotIn('margin:0',p['side'].get('style'))
        self.assertIn('margin-top:0!important;margin-bottom:0!important',p['side'].get('style'))
        self.assertIsNone(p['verse'].get('style'));self.assertEqual(p['end'].get('style'),'text-align: end')
        generated=files['EPUB/folio-reading.css'].decode()
        self.assertIn('p.'+marker+' {',generated);self.assertNotIn('p.folio-prose {',generated)
        self.assertIn('p[class="p1"]{font-style:italic}',root.find(hf.H+'head').find(hf.H+'style').text)
        check_epub(b.o)
        # Presence-sensitive author selectors can prohibit both class and
        # inline geometry additions. Preserve those originally plain nodes.
        b.o=b.p/'presence.epub'
        files,root=self.converted('<p id="plain">Plain author text</p>', '<style>p[class]{font-style:italic} p[style]{color:red}</style>')
        p=root.find(".//*[@id='plain']");self.assertIsNone(p.get('class'));self.assertIsNone(p.get('style'))
        check_epub(b.o)

    def test_local_image_fallback_and_srcset_commas_data(self):
        b=self.b;(b.p/'ink,v2.png').write_bytes(hf.png())
        inline=base64.b64encode(hf.png()).decode('ascii')
        body=('<img src="missing.png" srcset="ink,v2.png 1x" alt="local">'
              '<img src="https://test.invalid/missing" srcset="ink,v2.png 1x" alt="offline">'
              f'<img srcset="data:image/png;base64,{inline} 2x, other.png 1x" alt="data">')
        files,root=self.converted(body)
        imgs=root.findall('.//'+hf.H+'img')
        self.assertEqual([x.get('alt') for x in imgs],['local','offline','data'])
        self.assertTrue(all(data(files,x)==hf.png() for x in imgs))
        check_epub(b.o)
        if fixture_binary.is_file():
            b.html('<img src="https://test.invalid/missing" srcset="ink,v2.png 1x" alt="network fallback">')
            r=subprocess.run([fixture_binary,b.i,b.p/'network','1','online'],capture_output=True,text=True,timeout=30)
            self.assertEqual(r.returncode,0,r.stderr)
            with zipfile.ZipFile(b.p/'network-1.epub') as z:
                image=ET.fromstring(z.read('EPUB/chapter-0001.xhtml')).find('.//'+hf.H+'img')
                self.assertIsNotNone(image);self.assertEqual(image.get('alt'),'network fallback');self.assertEqual(z.read('EPUB/'+image.get('src')),hf.png())
            self.assertIn('start missing',r.stdout)
            self.assertNotIn('start ink',r.stdout)
        b.html('<img src="../private.png" srcset="ink,v2.png 1x">')
        previous=b.o.read_bytes();b.runapp(ok=False);self.assertEqual(previous,b.o.read_bytes())

    def test_css_image_set_real_links_not_type_or_comments(self):
        b=self.b;(b.p/'ink,v2.png').write_bytes(hf.png())
        files,root=self.converted('<p>Illustration background</p>',
            '<style>p {background-image:image-set("ink,v2.png" 1x type("image/png"), url("ink,v2.png") 2x)}'
            'p:before {content:"url(fake.png)"} /* "ignored.png" */</style>')
        css=root.find(hf.H+'head').find(hf.H+'style').text
        self.assertNotIn('ink,v2.png',css);self.assertIn('type("image/png")',css)
        import re
        paths=re.findall(r'url\("([^"]+)"\)',css)
        self.assertEqual(len(paths),2)
        for path in paths:self.assertEqual(files['EPUB/'+path],hf.png())
        self.assertIn('"url(fake.png)"',css);self.assertIn('"ignored.png"',css)
        check_epub(b.o)

    def test_graphical_afterword_and_web_link(self):
        b=self.b
        stock='<p class="message">Please drop by the Archive and <a href="https://archiveofourown.org/works/123#comments">comment</a> to let the creator know if you enjoyed their work!</p>'
        svg='<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path d="M1 1L4 1L1 4Z"/></svg>'
        for i,after in enumerate((svg,'<p class="message">Author end note</p>',stock.replace('</p>',svg+'</p>'),stock,stock.replace('/works/123#comments','/works/123/comments/new'))):
            b.o=b.p/(f'after-{i}.epub')
            files,root=self.converted('<p id="available">Local text</p><a href="https://archiveofourown.org/works/123#available">Known</a>'
                  '<a href="https://archiveofourown.org/works/123#comments">Read comments</a>'
                  '<script id="webonly">void 0</script><a href="https://archiveofourown.org/works/123#webonly">Web only</a>',
                  after='<div id="afterword"><h2 class="toc-heading">Afterword</h2>'+after+'</div>')
            self.assertEqual([a.get('href') for a in root.iter(hf.H+'a')],
                             ['chapter-0001.xhtml#available','https://archiveofourown.org/works/123#comments','https://archiveofourown.org/works/123#webonly'])
            if i<3:self.assertIn('EPUB/afterword.xhtml',files)
            else:self.assertNotIn('EPUB/afterword.xhtml',files)
            check_epub(b.o)

if __name__=='__main__':unittest.main(verbosity=2)
