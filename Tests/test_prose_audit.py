"""Synthetic public fixtures; exercise the shipping conversion and re-import entry points."""
import os, subprocess, tempfile, unittest, zipfile
from pathlib import Path
from xml.etree import ElementTree as ET
import test_folio as hf
from test_budget import make

APP=hf.APP
H="{http://www.w3.org/1999/xhtml}"
OPS="{http://www.idpf.org/2007/ops}"
SVG="{http://www.w3.org/2000/svg}"

def run(mode, i, o):
    before=i.read_bytes()
    result=subprocess.run([APP, mode, i, o],capture_output=True,timeout=90)
    assert i.read_bytes()==before
    assert result.returncode==0,result.stderr.decode()
    return result.stderr.decode()

def epub(file,body,head='',css=None):
    original=file.with_name('skeleton.epub')
    make(original,{})
    with zipfile.ZipFile(original) as src:
        d={k:src.read(k) for k in src.namelist()}
    if css is not None:
        d['book.opf']=d['book.opf'].replace(b'</manifest>',b'<item id="style" href="style.css" media-type="text/css"/></manifest>')
        d['style.css']=css.encode()
    d['text.xhtml']=d['text.xhtml'].decode().replace('</head>',head+'</head>').replace('</body>',body+'</body>').encode()
    with zipfile.ZipFile(file,'w') as z:
        for k,v in d.items(): z.writestr(k,v,compress_type=0 if k=='mimetype' else 8)

def chapter(file,mode):
    with zipfile.ZipFile(file) as z:
        return ET.fromstring(z.read('EPUB/chapter-0001.xhtml' if mode=='html' else 'text.xhtml'))

def marked(p):
    return any(s=='folio-prose' or s.startswith('folio-reflow-v1-') for s in p.get('class','').split())

class Prose(unittest.TestCase):
    def setUp(self):
        self.b=hf.Books(); self.b.setUp(); self.addCleanup(self.b.doCleanups)
        self.root=self.b.p

    def render(self,mode,body,head='',css=None):
        out=self.root/(mode+'.out.epub')
        if mode=='html':
            if css is not None: (self.root/'style.css').write_text(css)
            self.b.html(body,head)
            run('--convert',self.b.i,out)
        else:
            src=self.root/'source.epub';epub(src,body,head,css);run('--epub',src,out)
        return out

    def test_scene_breaks(self):
        for mode in ('html','epub'):
            def passage(t):return '<p>Prose '+t+'</p>'
            s=passage('a')
            for n,t in zip((1,1,3,1,1),'bcdef'):
                s+='<p>'+'<br/>'*n+'</p>'+passage(t)
            out=self.render(mode,s)
            for cycle in (1,2):
                with self.subTest(mode=mode,cycle=cycle):
                    doc=chapter(out,mode)
                    for parent in doc.iter():
                        if any(p.tag==H+'p' and ''.join(p.itertext())=='Prose a' for p in parent): break
                    seq=[(''.join(p.itertext()) or 'gap') for p in parent if p.tag==H+'p']
                    self.assertEqual(seq,['Prose a','Prose b','Prose c','gap','Prose d','Prose e','Prose f'])
                    gap=next(p for p in parent if p.tag==H+'p' and not ''.join(p.itertext()))
                    self.assertEqual(len(gap.findall(H+'br')),1)
                if cycle==1:
                    again=self.root/(mode+'.again.epub');run('--epub',out,again);out=again

    def test_layout(self):
        for mode in ('html','epub'):
            css='/* p {text-align:center} */ .p1 {white-space:pre-wrap; text-align:center} .p2 {margin:1em 0; text-indent:0} .p3 {text-align:right}'
            head='<link rel="stylesheet" href="style.css"/><style>.p4 { white-space: pre }</style>'
            s=''.join('<div>'+''.join(f'<p class="{cl}">{text} {n}</p>' for n in (1,2))+'</div>' for cl,text in [('p1','Embedded verse'),('p2','Usual prose'),('p4','Indented lines')])
            s+='<div class="p3"><p>Quotation one</p><p>Quotation two</p></div>'
            out=self.render(mode,s,head,css);doc=chapter(out,mode)
            for p in doc.iter(H+'p'):
                text=''.join(p.itertext())
                if not text.startswith(('Embedded','Usual','Indented','Quotation')): continue
                with self.subTest(mode=mode,p=text):
                    self.assertEqual(marked(p),text.startswith('Usual'))

    def test_html_effective_chapter_root(self):
        for i,selector in enumerate(('html > body > #chapters > .userstuff p.p1',
                                      'html > body.folio-reading > #chapters > .userstuff > p.p1')):
            body='<p class="p1">Verse A</p><p class="p1">Verse B</p><p class="p2">Prose A</p><p class="p2">Prose B</p>'
            self.b.html(body,'<style>'+selector+'{white-space:pre-wrap;text-align:center;text-indent:0!important}</style>')
            out=self.root/(str(i)+'.epub');run('--convert',self.b.i,out)
            doc=chapter(out,'html')
            self.assertEqual([marked(p) for p in doc.iter(H+'p')], [False,False,True,True],selector)

    def test_imported_layout_and_conditional_scope(self):
        for mode in ('html','epub'):
            src=self.root/(mode+'-import-in.'+('html' if mode=='html' else 'epub'))
            out=self.root/(mode+'-import-out.epub')
            # Metadata from an unrelated selector must not suppress all prose.
            inner='.other > p {text-align: center} @media screen {.p1 {white-space:pre-line}}'
            css='@import "inner.css"; .sample:before { content:"text-align:center"; }'
            head='<link rel="stylesheet" href="style.css"/>'
            body='<p class="p1">Verse A</p><p class="p1">Verse B</p><p>Prose A</p><p>Prose B</p>'
            if mode=='html':
                self.b.html(body,head); src=self.b.i
                (self.root/'style.css').write_text(css);(self.root/'inner.css').write_text(inner)
                run('--convert',src,out)
            else:
                donor=self.root/'import.epub';epub(donor,body,head,css)
                with zipfile.ZipFile(donor) as original, zipfile.ZipFile(src,'w') as archive:
                    for m in original.infolist():
                        data=original.read(m)
                        if m.filename=='book.opf':
                            data=data.replace(b'</manifest>',b'<item id="inner" media-type="text/css" href="inner.css"/></manifest>')
                        archive.writestr(m,data)
                    archive.writestr('inner.css',inner)
                run('--epub',src,out)
            pp=chapter(out,mode).findall('.//'+H+'p')
            self.assertEqual([marked(p) for p in pp if ''.join(p.itertext()).startswith(('Verse','Prose'))],
                             [False,False,True,True],mode)

    def test_namespaces(self):
        for prefix in ('epub','bk'):
            with self.subTest(prefix=prefix):
                self.b.html('<p>One paragraph</p><p '+prefix+':type="footnote">Private note</p><p>Next paragraph</p><svg xmlns="http://www.w3.org/2000/svg" aria-labelledby="picture-name" viewBox="0 0 20 20"><title id="picture-name">Triangle</title><desc>Three corners</desc><path d="M1 1L4 1L1 4Z"/></svg><img '+prefix+':type="cover" alt="Designated" src="рисунки/тест 1.png"/>')
                html=self.b.i.read_text().replace('<!doctype html>', '<?xml version="1.0" encoding="UTF-8"?>').replace('<html lang="en">','<html xmlns="http://www.w3.org/1999/xhtml" xmlns:'+prefix+'="http://www.idpf.org/2007/ops" lang="en">').replace('<meta charset="utf-8">','<meta charset="utf-8"/>')
                src=self.root/(prefix+'.xhtml');src.write_text(html)
                out=self.root/(prefix+'.epub');run('--convert',src,out);doc=chapter(out,'html')
                note=next(n for n in doc.iter(H+'p') if ''.join(n.itertext())=='Private note')
                self.assertEqual(note.get(OPS+'type'),'footnote');self.assertFalse(marked(note))
                image=doc.find('.//'+SVG+'svg'); title=image.find(SVG+'title')
                self.assertIsNotNone(title);self.assertEqual(title.get('id'),image.get('aria-labelledby'))
                self.assertEqual(title.text,'Triangle');self.assertEqual(image.find(SVG+'desc').text,'Three corners')
                with zipfile.ZipFile(out) as z:
                    manifest=ET.fromstring(z.read('EPUB/content.opf')).find('{*}manifest')
                    self.assertTrue(any('cover-image' in f.get('properties','').split() for f in manifest))

    def test_uncertain_and_near_cap(self):
        src=self.root/'ambiguous.epub';out=self.root/'unchanged.epub'
        epub(src,'<p>First line</p><p>Second line</p>',head='<style>p:not(.known){white-space:pre}</style>')
        stderr=run('--epub',src,out)
        self.assertEqual(src.read_bytes(),out.read_bytes());self.assertIn('layout',stderr.lower())
        # Leave a legal chapter almost no space for additional attributes.
        src=self.root/'dense.epub';out=self.root/'retained.epub'
        body='<p id="a">A</p><p id="b">B</p>';epub(src,body)
        with zipfile.ZipFile(src) as z: remaining=9*1024*1024-z.getinfo('text.xhtml').file_size-8
        fill=remaining//2
        epub(src,body.replace('>A<','>A'+'a'*fill+'<').replace('>B<','>B'+'b'*fill+'<'))
        stderr=run('--epub',src,out)
        self.assertEqual(src.read_bytes(),out.read_bytes());self.assertIn('layout',stderr.lower())
        again=self.root/'retained-again.epub';run('--epub',out,again)
        self.assertEqual(src.read_bytes(),again.read_bytes())

    def test_long_chapter(self):
        count=65000;body=''.join('<p id="a%d">Line.</p>'%n for n in range(count))
        src=self.root/'large.epub';epub(src,body);out=self.root/'one.epub';again=self.root/'two.epub'
        run('--epub',src,out)
        with zipfile.ZipFile(out) as z: size=z.getinfo('text.xhtml').file_size
        self.assertLessEqual(size,12*1024*1024)
        ps=list(chapter(out,'epub').iter(H+'p'))
        self.assertEqual([p.get('id') for p in ps],['a%d'%n for n in range(count)])
        self.assertTrue(all(''.join(p.itertext())=='Line.' and marked(p) for p in ps))
        self.assertTrue(all('style' not in p.attrib for p in ps))
        run('--epub',out,again);self.assertEqual(out.read_bytes(),again.read_bytes())

if __name__=='__main__': unittest.main()
