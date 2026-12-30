"""Synthetic, isolated history and feedback regressions for ready EPUB operations."""
import email
from email import policy
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import uuid

from test_budget import make
from test_folio import APP, png
from test_recovery import bin as fixture_binary


class AuditDiagnostics(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name)
        self.home=self.root/'profile'
        self.home.mkdir()
        self.history=self.home/'Library/Application Support/app.folio.htmltoepub/Operations'
        self.env=dict(os.environ,CFFIXED_USER_HOME=str(self.home))
        self.source=self.root/'MarkerSecretBook.epub'
        self.dest=self.root/'MarkerSecretExport.epub'
        make(self.source,{},title='MarkerSecretTitle')

    def call(self,*args,expected=0,binary=APP):
        r=subprocess.run([binary,*args],env=self.env,capture_output=True,timeout=30)
        self.assertEqual(r.returncode,expected,r.stderr.decode(errors='replace'))
        return r.stdout.decode()

    def recent(self):
        return self.call('--history').splitlines()

    def report(self,row,*contains):
        log=self.call('--diagnostics',row.split()[-1])
        for word in contains:self.assertIn(word,log)
        for word in ('MarkerSecret','/Users/','https:','cookie','authorization'):
            self.assertNotIn(word.lower(),log.lower())
        self.assertLessEqual(len(log.encode()),32768)
        return log

    def fixture(self,mode,base='-'):
        return self.call(self.source,str(base),'1',mode,binary=fixture_binary)

    def test_epub_cli_open_and_optimize_are_distinct(self):
        self.call('--epub',self.source,self.dest)
        rows=self.recent()
        self.assertEqual(len(rows),2)
        self.assertTrue(rows[0].startswith('Optimizing EPUB'),rows)
        self.assertTrue(rows[1].startswith('Opening EPUB'),rows)
        optimize=self.report(rows[0],'Success','Input EPUB','Packaging EPUB','Atomic save','EPUB ')
        opened=self.report(rows[1],'Success','Input EPUB','Parsing book structure')
        self.assertNotIn('Reading HTML',opened+optimize)
        self.assertNotIn('HTML → EPUB export',opened+optimize)
        self.assertTrue(self.dest.is_file())
        old=self.dest.read_bytes()
        self.call('--epub',self.source,self.dest,expected=1)
        rows=self.recent()
        self.report(rows[0],'Optimizing EPUB','Error','Atomic save')
        self.assertEqual(self.dest.read_bytes(),old)
        self.call('--epub',self.source,self.root/'unused.epub','--picture','99',expected=2)
        self.report(self.recent()[0],'Optimizing EPUB','Cover selected','Error')
        broken=self.root/'MarkerSecretBroken.epub'
        broken.write_bytes(b'Not a ZIP: MarkerSecret')
        self.call('--epub',broken,self.root/'never-created.epub',expected=1)
        self.report(self.recent()[0],'Opening EPUB','Error')
        self.assertFalse((self.root/'never-created.epub').exists())

    def test_epub_cover_operations_have_specific_stages(self):
        image=self.root/'MarkerSecretCover.png'
        image.write_bytes(png())
        self.call('--epub',self.source,self.dest,'--cover',image)
        self.report(self.recent()[0],'Optimizing EPUB','Cover selected','Success')
        removed=self.root/'without-cover.epub'
        self.call('--epub',self.dest,removed,'--no-cover')
        self.report(self.recent()[0],'Optimizing EPUB','Removing cover','Success')
        self.assertTrue(removed.is_file())

    @unittest.skipUnless(fixture_binary.is_file(),"fixture executable not built")
    def test_epub_open_cancel_and_preview_not_written(self):
        self.fixture('epub-open-cancel')
        rows=self.recent()
        self.assertEqual(len(rows),1)
        self.report(rows[0],'Opening EPUB','Cancel')
        self.fixture('epub-preview',self.dest)
        rows=self.recent()
        self.assertEqual(len(rows),3)
        self.report(rows[0],'Optimizing EPUB','Cancel','Temporary EPUB')
        self.report(rows[1],'Opening EPUB','Success')
        self.assertFalse(self.dest.exists())

    @unittest.skipUnless(fixture_binary.is_file(),"fixture executable not built")
    def test_legacy_record_and_last_failure_survive_success_and_limit(self):
        self.history.mkdir(parents=True)
        record=self.history/(str(uuid.uuid4())+'.f1')
        # Schema 1 existing record. FExport=3, FDenied=9, FWritten=22.
        events=[(3,0,0,0,0),(9,2,7,3,2),(22,5,0,0,0)]
        header=(1,1,10,0,26,26,3,0,1,1,5,1234,5678,1,1,len(events),0)
        record.write_bytes(struct.pack('<17I',*header)+b''.join(struct.pack('<5I',*e) for e in events))
        self.report(self.recent()[0],'HTML → EPUB export','Success','HTTP 4xx')
        previous=self.fixture('summary-only').strip()
        self.assertEqual(previous,'Operation 3, result 1, last stage 22, failure 2, attempts 3')
        eml=self.root/'local-only.eml'
        current=self.fixture('journal-audit',eml).strip()
        self.assertEqual(current,'Operation 3, result 1, last stage 21, failure 2, attempts 4')
        latest=self.report(self.recent()[0],'Some events omitted','HTTP 4xx','attempts 4','Atomic save')
        self.assertNotIn('MarkerSecret',latest)
        msg=email.message_from_bytes(eml.read_bytes(),policy=policy.default)
        attachments=list(msg.iter_attachments())
        self.assertEqual(len(attachments),1)
        self.assertEqual(attachments[0].get_payload(decode=True).decode(),current)
        self.assertNotIn('MarkerSecret',eml.read_text(errors='replace'))
        self.assertTrue(all(f.stat().st_size<=68+2048*20 for f in self.history.glob('*.f1')))


if __name__=='__main__':unittest.main()
