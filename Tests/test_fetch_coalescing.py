"""Actual offline fixture transport: raw slots stay distinct, requests coalesce."""
import collections, os, subprocess, tempfile, unittest, zipfile
from pathlib import Path
from xml.etree import ElementTree as ET
import test_folio as hf
H=hf.H; png=hf.png
from test_gallery import png as sized_png

fixture=Path(os.environ.get('FOLIO_FIXTURE_BINARY','build/FolioFixture')).resolve()

class Fetch(unittest.TestCase):
    def setUp(self):
        self.b=hf.Books();self.b.setUp();self.addCleanup(self.b.doCleanups)
    def run_case(self,urls,rounds=1,mode='online',head=''):
        self.b.html(''.join(f'<p>Picture {i} <img id="image-{i}" src="{url}" alt="alt-{i}"></p>'
                            for i,url in enumerate(urls)),head)
        name=self.b.p/'fetch'
        r=subprocess.run([fixture,self.b.i,name,str(rounds),mode],capture_output=True,text=True,timeout=40)
        self.assertEqual(r.returncode,0,r.stderr)
        counts=collections.Counter()
        for line in r.stdout.splitlines():
            if line.startswith('start ') and line.endswith(' media.invalid'):
                counts[line.split()[1]]+=1
        output=[name.with_name(name.name+f'-{i}.epub') for i in range(1,rounds+1)]
        return counts,output,r
    def slots(self,file):
        with zipfile.ZipFile(file) as z:
            self.assertIsNone(z.testzip())
            doc=ET.fromstring(z.read('EPUB/chapter-0001.xhtml'))
            return [(node.get('id'), z.read('EPUB/'+node.get('src')) if node.tag==H+'img' else ''.join(node.itertext()))
                    for node in doc.iter() if node.get('id','').startswith('image-')]
    def test_exact_audit_case_and_signed_queries(self):
        urls=['https://test.invalid/example#one','https://test.invalid/example#two','//test.invalid/example']
        counts,files,_=self.run_case(urls)
        self.assertEqual(counts,{'example':1})
        self.assertEqual([x[0] for x in self.slots(files[0])],[f'image-{i}' for i in range(3)])
        for p in files:p.unlink()
        signed=urls+['https://test.invalid/example?sig=a%2Fb%3D','//test.invalid/example?sig=a%2Fb%3D#x',
                     'https://test.invalid/example?sig=b%2Fa%3D']
        counts,files,_=self.run_case(signed)
        self.assertEqual(counts,{'example':3})
        self.assertEqual(len(self.slots(files[0])),6)
    def test_transient_and_unlimited_retries(self):
        for name,rounds,expected in [('flaky',3,2),('missing',7,7),('blocked',3,1)]:
            urls=[f'https://test.invalid/{name}#one',f'https://test.invalid/{name}#two',f'//test.invalid/{name}']
            counts,files,_=self.run_case(urls,rounds)
            self.assertEqual(counts,{name:expected},name)
            for path in files:
                rows=self.slots(path);self.assertEqual([x[0] for x in rows],[f'image-{i}' for i in range(3)])
                if name=='flaky':self.assertTrue(all(isinstance(x[1],bytes) for x in rows))
                else:self.assertTrue(all(f'#{i+1}' in x[1] or f'№{i+1}' in x[1] for i,x in enumerate(rows)),rows)
                path.unlink()
    def test_local_replacement_is_per_raw_slot(self):
        replacement=self.b.p/'local';replacement.mkdir()
        image=sized_png(6,5);(replacement/'2.png').write_bytes(image)
        urls=['https://test.invalid/example#one','https://test.invalid/example#two','//test.invalid/example']
        counts,files,_=self.run_case(urls,mode='fetch-local')
        self.assertEqual(counts,{'example':1})
        rows=self.slots(files[0]);self.assertEqual(rows[1][1],image)
        self.assertEqual(rows[0][1],rows[2][1]);self.assertNotEqual(rows[0][1],image)
    def test_gallery_then_disk_cover_and_new_job_cache(self):
        (self.b.p/'disk.png').write_bytes(png())
        urls=['https://test.invalid/example#one','//test.invalid/example#two']
        counts,files,r=self.run_case(urls,mode='fetch-cover-cycle',head='<link rel="cover" href="https://test.invalid/missing"/>')
        self.assertEqual(counts,{'example':1,'missing':1})
        self.assertNotIn('unexpected review',r.stderr)
        self.assertTrue(all(isinstance(x[1],bytes) for x in self.slots(files[0])))
        files[0].unlink()
        counts,files,r=self.run_case(urls,mode='fetch-reuse')
        self.assertEqual(counts,{'example':1})
        self.assertTrue(all(isinstance(x[1],bytes) for x in self.slots(files[0])))

    def test_shared_body_cover_and_failed_previous_job(self):
        (self.b.p/'disk.png').write_bytes(png())
        urls=['//test.invalid/missing#body']
        counts,files,r=self.run_case(urls,mode='fetch-cover-shared',
            head='<link rel="cover" href="https://test.invalid/missing#cover"/>')
        # One gallery fetch; two explicit retries of the body slot only.
        self.assertEqual(counts,{'missing':3})
        self.assertEqual([x for x in r.stderr.splitlines() if x.startswith('review slots')],
                         ['review slots 2']*3)
        files[0].unlink()
        counts,files,_=self.run_case(urls,mode='fetch-reuse-failure')
        self.assertEqual(counts,{'missing':2}) # failure not reused across jobs

    def test_access_policy_is_not_canonicalized_away(self):
        urls=['https://test.invalid/example#one','https://fixture:password@test.invalid/example']
        counts,files,_=self.run_case(urls)
        self.assertEqual(counts,{'example':1})
        rows=self.slots(files[0])
        self.assertTrue(isinstance(rows[0][1],bytes) and isinstance(rows[1][1],str))
        self.assertNotIn('password',rows[1][1])

if __name__=='__main__':unittest.main()
