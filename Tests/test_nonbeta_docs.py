"""Non-beta packaging docs must follow actual configured bundle metadata."""
from pathlib import Path
import plistlib, subprocess, sys, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]
class Documents(unittest.TestCase):
    def setUp(self):
        self.home=tempfile.TemporaryDirectory();self.addCleanup(self.home.cleanup)
        self.app=Path(self.home.name)/'Folio.app'
        self.resources=self.app/'Contents/Resources';self.resources.mkdir(parents=True)
    def package(self,mode,build,feed=None, *,name=None,ok=True):
        info=dict(CFBundleShortVersionString='3.7.2',CFBundleVersion=str(build),LSMinimumSystemVersion='12.0')
        if feed: info['SUFeedURL']=feed
        (self.resources.parent/'Info.plist').write_bytes(plistlib.dumps(info))
        suffix='-PRIVATE-ADHOC' if mode=='staging' else ''
        name=name or f'Folio-3.7.2-{build}-universal{suffix}'
        r=subprocess.run([sys.executable,ROOT/'Release/nonbeta.py',mode,self.app,name],capture_output=True)
        self.assertEqual(r.returncode==0,ok,r.stderr.decode())
        if not ok:return
        install=(self.resources/'INSTALL.md').read_text()
        notes=(self.resources/'NOTES.md').read_text()
        for value in (install,notes):
            self.assertIn(f'3.7.2 ({build})',value)
            self.assertNotIn('1.10.0 (21)',value)
            self.assertNotRegex(value,r'@[A-Z_]+@')
        self.assertIn(name+'.dmg',install)
        return install,notes
    def test_staging_disabled(self):
        docs=self.package('staging',26)
        for text in docs:
            self.assertIn('PRIVATE AD HOC',text);self.assertIn('not notarized',text)
            self.assertIn('disabled in PRIVATE',text)
    def test_staging_actual_qa_bundle(self):
        for text in self.package('staging',37,'http://127.0.0.1:7654/appcast.xml'):
            self.assertIn('local QA feed only',text);self.assertNotIn('disabled in PRIVATE',text)
    def test_release(self):
        for text in self.package('release',44,'https://github.com/example/test/releases/latest/download/appcast.xml'):
            self.assertIn('Developer ID release',text);self.assertIn('notarization',text)
            self.assertIn('signed production update channel',text)
            self.assertNotIn('PRIVATE',text)
    def test_reject_stale_wrong_edition(self):
        self.package('staging',26,name='Folio-3.7.2-21-universal-PRIVATE-ADHOC',ok=False)
        self.package('staging',37,'https://github.com/example/test/releases/latest/download/appcast.xml',ok=False)
        self.package('release',44,ok=False)
        self.package('beta',44,ok=False)
if __name__=='__main__':unittest.main()
