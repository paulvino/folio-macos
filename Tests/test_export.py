"""Integration checks using the real app and the offline transport."""
import os,subprocess,unittest,zipfile
from pathlib import Path
import test_folio
from test_recovery import execute,bin

class Export(unittest.TestCase):
    def setUp(self):
        self.b=test_folio.Books()
        self.b.setUp()
        self.addCleanup(self.b.doCleanups)

    def test_limit(self):
        b=self.b
        ch='<div class="meta group"><h2 class="heading">Chapter</h2></div><div class="userstuff">Text</div>'
        b.html(ch*2000,chaptered=True)
        b.runapp()
        with zipfile.ZipFile(b.o) as z:
            self.assertEqual(len([s for s in z.namelist() if s.startswith('EPUB/chapter-')]),2000)
        old=b.o.read_bytes()
        for after in ('','<div id="afterword"><p>Notes</p></div>'):
            b.html(ch*2001,chaptered=True,after=after)
            self.assertIn('2000',b.runapp(ok=False).stderr)
            self.assertEqual(old,b.o.read_bytes())

    def test_report_and_shared_placeholder(self):
        b=self.b
        b.html(''.join(f'<img src="https://example.invalid/{i}" alt="picture">' for i in range(100)))
        result=b.runapp('--allow-placeholders')
        self.assertEqual(result.stderr.count('Image #'),100)
        d,_,_=b.read()
        self.assertFalse(any('unavailable' in n for n in d))
        self.assertEqual(d['EPUB/chapter-0001.xhtml'].count(b'folio-unavailable'),100)
        b.html('<img src="https://example.invalid/a"/>','<style>p{background:url(https://example.invalid/a)}div{background:url(https://example.invalid/b)}</style>')
        b.runapp('--allow-placeholders')
        d,_,_=b.read()
        self.assertEqual([x for x in d if 'unavailable' in x],['EPUB/folio-unavailable.png'])
        self.assertEqual(d['EPUB/chapter-0001.xhtml'].count(b'folio-unavailable.png'),2)

    def test_auto_batches(self):
        r,c,a,w,host,total=execute([f'item{i}' for i in range(24)],1,'online')
        self.assertEqual((r.returncode,c,len(a)),(0,[24],24),r.stderr)
        self.assertLessEqual(host,2)
        self.assertLessEqual(total,3)

    def test_review_once_before_render(self):
        r,c,a,w,_,_=execute(['first','manual'],1,'review')
        self.assertEqual((r.returncode,c,a['first'],a['manual']),(0,[2],1,6),r.stderr)
        self.assertIn('reviews=2 archives=1',r.stderr)

    def test_cancel_stages(self):
        b=self.b
        b.html('<p>Text <em>test</em></p>'*12000)
        dest=b.p/'out-1.epub'
        for stage in ['render','archive']:
            dest.write_bytes(b'original')
            r=subprocess.run([bin,b.i,b.p/'out','1',stage],capture_output=True,timeout=10)
            self.assertEqual(r.returncode,3,r.stderr)
            self.assertEqual(dest.read_bytes(),b'original')

    def test_epubcheck(self):
        if not os.getenv('EPUBCHECK_JAR'):self.skipTest('Set EPUBCHECK_JAR to run EPUBCheck')
        b=self.b
        cases=[('<p>Text &amp; <strong>style</strong>.</p>',False,[]),
               ('<div class="meta group"><h2 class="heading">One</h2></div><div class="userstuff"><p><a href="#end">Next</a></p></div><div class="meta group"><h2 class="heading">Two</h2></div><div class="userstuff"><p id="end">End</p></div>',True,[]),
               ('<p><img src="рисунки/тест%201.png" alt="image"></p>',False,['--cover',b.pic]),
               ('<p><img src="https://example.invalid/image" alt="missing"></p>',False,['--allow-placeholders'])]
        for body,multi,args in cases:
            b.html(body,chaptered=multi)
            b.runapp(*args)
            subprocess.run([os.environ.get('JAVA','java'),'-jar',os.environ['EPUBCHECK_JAR'],str(b.o),'--failonwarnings'],check=True,timeout=45)

if __name__=='__main__':unittest.main(verbosity=2)
