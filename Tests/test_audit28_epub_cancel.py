"""Three long synthetic chapters plus a WebP format-changing remap."""
import base64, os, subprocess,tempfile,unittest,zipfile
from pathlib import Path
from test_folio import ROOT
from test_budget import make
from test_audit28_epub_budget import files,pack
from webp_fixtures import WEBP

BINARY=ROOT/'build/Audit28RemapCancel'


def long_epub(src):
    make(src,{'art.webp':base64.b64decode(WEBP[(1201,True)])});d=files(src)
    d['book.opf']=d['book.opf'].replace(b'image/jpeg',b'image/webp').replace(b'</manifest>',b'<item id="second" href="second.xhtml" media-type="application/xhtml+xml"/><item id="third" href="third.xhtml" media-type="application/xhtml+xml"/></manifest>').replace(b'</spine>',b'<itemref idref="second"/><itemref idref="third"/></spine>')
    content=(b'<p>Ordinary prose <em>and emphasis</em> in a long book.</p>'*30000)
    for key in ('text.xhtml','second.xhtml','third.xhtml'):
        d[key]=d['text.xhtml'].split(b'</body>')[0]+b'<div>'+content+b'</div></body></html>' if key=='text.xhtml' else d['text.xhtml']
    pack(src,d)


@unittest.skipUnless(BINARY.is_file(),'native remap checkpoint fixture unavailable')
class RemapCancel(unittest.TestCase):
    def test_exact_remap_cancel(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);src=p/'long.epub';long_epub(src);original=src.read_bytes()
            out=p/'output.epub';out.write_bytes(b'PREEXISTING DESTINATION')
            r=subprocess.run([BINARY,src,out,'cancel'],capture_output=True,timeout=90)
            self.assertEqual(r.returncode,0,r.stdout.decode()+r.stderr.decode());self.assertEqual(out.read_bytes(),b'PREEXISTING DESTINATION');self.assertEqual(src.read_bytes(),original);self.assertFalse(list(p.glob('.folio-*')))
            self.assertIn(b'cancelled=1 visits=12',r.stdout);print(r.stdout.decode().strip())
            dest=p/'success.epub';r=subprocess.run([BINARY,src,dest,'measure'],capture_output=True,timeout=90)
            self.assertEqual(r.returncode,0,r.stdout.decode()+r.stderr.decode());self.assertEqual(src.read_bytes(),original)
            f=files(dest);self.assertNotIn('art.webp',f);self.assertTrue(all(f[name].count(b'<p ')+f[name].count(b'<p>')==30000 for name in ('text.xhtml','second.xhtml','third.xhtml')));print(r.stdout.decode().strip())

if __name__=='__main__':unittest.main()
