"""Cooperative ZIP, validation and EPUB workflow cancellation, offline."""
import hashlib
import os
from pathlib import Path
import random
import subprocess
import tempfile
import unittest
import zipfile

from test_folio import APP
from test_prose_audit import epub
from test_recovery import bin as fixture_binary


@unittest.skipUnless(fixture_binary.is_file(),"fixture executable not built")
class CancellationAudit(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name)
        home=self.root/'profile';home.mkdir()
        self.env=dict(os.environ,CFFIXED_USER_HOME=str(home))
        self.output=self.root/'output.epub'

    def call(self,binary,*args):
        r=subprocess.run([binary,*args],env=self.env,capture_output=True,timeout=60)
        self.assertEqual(r.returncode,0,r.stderr.decode(errors='replace'))
        return r.stdout.decode()

    def fixture(self,source,mode):
        before=hashlib.sha256(source.read_bytes()).digest()
        self.call(fixture_binary,source,self.output,'1',mode)
        self.assertEqual(hashlib.sha256(source.read_bytes()).digest(),before)

    def test_zip_entry_checkpoints_and_byte_identity(self):
        source=self.root/'zip.epub'
        with zipfile.ZipFile(source,'w') as z:
            # Deliberately only three ZIP members: the 12th checkpoint must
            # occur inside the large member, not merely between members.
            z.writestr('mimetype',b'application/epub+zip',compress_type=0)
            z.writestr('META-INF/pad.bin',b'large member\n'*900000,compress_type=8)
            z.writestr('META-INF/random.bin',random.Random(42).randbytes(2*1024*1024),compress_type=0)
        self.fixture(source,'zip-cancel-audit')
        self.assertFalse(self.output.exists())

    def test_large_target_checks_and_real_epub_cancel_result(self):
        source=self.root/'long.epub'
        epub(source,''.join('<p id="a%d"><a href="#a%d">Line.</a></p>'%(i,i) for i in range(65000)))
        self.fixture(source,'epub-target-cancel')
        self.fixture(source,'epub-open-during-cancel')
        log=self.call(APP,'--diagnostics')
        self.assertIn('Opening EPUB',log)
        self.assertIn('Cancel',log)
        self.assertNotIn('\nError',log)
        self.fixture(source,'epub-optimize-during-cancel')
        self.assertFalse(self.output.exists())
        log=self.call(APP,'--diagnostics')
        self.assertIn('Optimizing EPUB',log)
        self.assertIn('Cancel',log)
        self.assertNotIn('\nError',log)
        self.output.write_bytes(b'PREEXISTING DESTINATION')
        self.fixture(source,'epub-optimize-during-cancel')
        self.assertEqual(self.output.read_bytes(),b'PREEXISTING DESTINATION')


if __name__=='__main__':unittest.main()
