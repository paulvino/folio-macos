"""Isolated fault injection for the same promotion used by build.sh local."""
import errno, shutil, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Release'))
import local_install as local

class LocalPromotion(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        base=Path(self.temp.name);self.dist=base/'dist';self.dist.mkdir()
        self.app=base/'new.app';self.app.mkdir();(self.app/'payload').write_bytes(b'new')
        self.dmg=base/'new.dmg';self.dmg.write_bytes(b'new image')
        (self.dist/'Folio.app').mkdir();(self.dist/'Folio.app/payload').write_bytes(b'old')
        (self.dist/'Folio.dmg').write_bytes(b'old image')
    def assertOld(self):
        self.assertEqual((self.dist/'Folio.app/payload').read_bytes(),b'old')
        self.assertEqual((self.dist/'Folio.dmg').read_bytes(),b'old image')
        self.assertFalse([p for p in self.dist.glob('.local.*') if p.is_dir()])
    def prepare(self, app, dmg, pending):
        shutil.copytree(app,pending/'Folio.app')
        shutil.copyfile(dmg,pending/'Folio.dmg')
    def test_partial_ditto_failure(self):
        # Actual production prepare() fails immediately after a partial copy,
        # before any rename or deletion of a previous local output.
        def failed_ditto(args, **kw):
            self.assertEqual(args[0],'/usr/bin/ditto')
            Path(args[-1]).mkdir(); (Path(args[-1])/'partial').write_bytes(b'x')
            raise OSError(errno.ENOSPC,'fixture disk full')
        with patch.object(local.subprocess,'run',side_effect=failed_ditto), self.assertRaises(OSError):
            local.promote(self.app,self.dmg,self.dist)
        self.assertOld()
    def test_partial_dm_copy(self):
        def partial(a,d,p):
            shutil.copytree(a,p/'Folio.app')
            (p/'Folio.dmg').write_bytes(b'partial')
            raise OSError(errno.ENOSPC,'fixture disk full')
        with self.assertRaises(OSError): local.promote(self.app,self.dmg,self.dist,prepare_pair=partial)
        self.assertOld()
    def test_second_rename_rolls_back_first(self):
        def rename(a,b,mode):
            if b==self.dist/'Folio.dmg':raise OSError(errno.EACCES,'fixture')
            local.atomic_rename(a,b,mode)
        with self.assertRaises(OSError):
            local.promote(self.app,self.dmg,self.dist,prepare_pair=self.prepare,rename=rename)
        self.assertOld()
    def test_failed_rollback_retains_old_bundle(self):
        def rename(a,b,mode):
            if b==self.dist/'Folio.dmg' or a==self.dist/'Folio.app':
                raise OSError(errno.EACCES,'fixture')
            local.atomic_rename(a,b,mode)
        with self.assertRaisesRegex(RuntimeError,'Previous local outputs retained'):
            local.promote(self.app,self.dmg,self.dist,prepare_pair=self.prepare,rename=rename)
        saved,=(p for p in self.dist.glob('.local.*') if p.is_dir())
        self.assertEqual((saved/'Folio.app/payload').read_bytes(),b'old')
        self.assertEqual((self.dist/'Folio.dmg').read_bytes(),b'old image')
    def test_success_and_first_install(self):
        local.promote(self.app,self.dmg,self.dist,prepare_pair=self.prepare)
        self.assertEqual((self.dist/'Folio.app/payload').read_bytes(),b'new')
        self.assertEqual((self.dist/'Folio.dmg').read_bytes(),b'new image')
        self.assertFalse([p for p in self.dist.glob('.local.*') if p.is_dir()])
        # The exclusive path works without a pre-existing pair.
        shutil.rmtree(self.dist/'Folio.app');(self.dist/'Folio.dmg').unlink()
        local.promote(self.app,self.dmg,self.dist,prepare_pair=self.prepare)
        self.assertEqual((self.dist/'Folio.app/payload').read_bytes(),b'new')
        self.assertEqual((self.dist/'Folio.dmg').read_bytes(),b'new image')

if __name__ == '__main__': unittest.main()
