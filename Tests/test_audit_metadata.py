"""Synthetic public EPUB2/3 metadata, dependent refinements and actual-change dates."""
import os
import base64
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zipfile
from xml.etree import ElementTree as ET

from test_budget import make, noise
from test_folio import APP, png
from test_prose_audit import epub
from test_recovery import bin as fixture_binary
from webp_fixtures import WEBP

OPF='{http://www.idpf.org/2007/opf}'
DC='{http://purl.org/dc/elements/1.1/}'
OLD='2026-01-01T00:00:00Z'
RESOURCE='2024-02-02T03:04:05Z'
NEW_AUTHOR='New & Name'
NEW_TITLE='New title & story'


def write(path,files):
    with zipfile.ZipFile(path,'w') as z:
        for name,value in files.items():
            z.writestr(name,value,compress_type=0 if name=='mimetype' else 8)


def add_refined_date(data):
    return data.replace(b'</metadata>',f'<meta property="dcterms:modified" refines="#c">{RESOURCE}</meta></metadata>'.encode())


def synthetic(path,version):
    template=path.with_name('skeleton.epub')
    make(template,{})
    with zipfile.ZipFile(template) as z:d={n:z.read(n) for n in z.namelist()}
    if version==3:
        md=f'''<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="uid">urn:example:123</dc:identifier><dc:language>en</dc:language>
<dc:title id="subtitle">Keep subtitle</dc:title>
<dc:title id="title">Old Title</dc:title>
<dc:creator id="illustrator">Keep Illustrator</dc:creator>
<dc:creator id="author">First Author</dc:creator>
<dc:creator id="coauthor">Keep Coauthor</dc:creator>
<meta refines="#subtitle" property="title-type">subtitle</meta>
<meta refines="#title" property="title-type">main</meta>
<meta refines="#illustrator" property="role" scheme="marc:relators">ill</meta>
<meta refines="#author" property="role" scheme="marc:relators">aut</meta>
<meta refines="#coauthor" property="role" scheme="marc:relators">aut</meta>
<meta refines="#author" property="display-seq">1</meta>
<meta refines="#coauthor" property="display-seq">2</meta>
<meta refines="#author" property="file-as" id="a-sort">Author, First</meta>
<meta refines="#a-sort" property="alternate-script" id="a-sort-alt" xml:lang="ja">旧名</meta>
<meta refines="#author" property="alternate-script" xml:lang="ja">旧氏名</meta>
<meta refines="#title" property="file-as">Title, Old</meta>
<meta refines="#title" property="alternate-script" xml:lang="ja">旧題</meta>
<meta refines="#coauthor" property="file-as">Coauthor, Keep</meta>
<meta refines="#coauthor" property="alternate-script" xml:lang="ja">共同著者</meta>
<meta property="dcterms:modified">{OLD}</meta>
<meta property="dcterms:modified" refines="#c">{RESOURCE}</meta>
</metadata>'''
        data=d['book.opf']
        d['book.opf']=data[:data.index(b'<metadata')]+md.encode()+data[data.index(b'</metadata>')+len(b'</metadata>'):]
    else:
        d.pop('nav.xhtml')
        d['text.xhtml']=d['text.xhtml'].replace(b' xmlns:epub="http://www.idpf.org/2007/ops"',b'')
        d['book.opf']=b'''<package xmlns="http://www.idpf.org/2007/opf" xmlns:opf="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="uid">urn:example:123</dc:identifier><dc:language>en</dc:language>
<dc:title>Old Title</dc:title><dc:creator opf:role="ill" opf:file-as="Illustrator, Keep">Keep Illustrator</dc:creator>
<dc:creator opf:role="aut" opf:file-as="Author, First">First Author</dc:creator>
<dc:creator opf:role="aut" opf:file-as="Coauthor, Keep">Keep Coauthor</dc:creator>
<dc:date opf:event="publication">2025-01-01</dc:date>
</metadata><manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
<item id="c" href="text.xhtml" media-type="application/xhtml+xml"/></manifest>
<spine toc="ncx"><itemref idref="c"/></spine></package>'''
        d['toc.ncx']=b'''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head>
<meta name="dtb:uid" content="urn:example:123"/>
<meta name="dtb:depth" content="1"/><meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head>
<docTitle><text>Old Title</text></docTitle><navMap><navPoint id="start" playOrder="1"><navLabel><text>Test</text></navLabel><content src="text.xhtml#title"/></navPoint></navMap></ncx>'''
        # Proper EPUB2 XHTML doctype/content namespace; no HTML5-only elements.
    write(path,d)


def metadata(path):
    with zipfile.ZipFile(path) as z:
        return ET.fromstring(z.read('book.opf')).find(OPF+'metadata')


def byid(md,uid):
    return md.find(f".//*[@id='{uid}']")


def refined(md,target,prop):
    return [e for e in md.findall(OPF+'meta') if e.get('refines')=='#'+target and e.get('property')==prop]


def record(e):
    # Tail whitespace belongs to the XML container, not the metadata value.
    return (e.tag,tuple(sorted(e.attrib.items())),e.text,tuple(record(c) for c in e))


def date(md):
    entries=[e for e in md.findall(OPF+'meta') if e.get('property')=='dcterms:modified' and not e.get('refines')]
    assert len(entries)==1
    return entries[0].text


class AuditMetadata(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root=Path(tmp.name)
        home=self.root/'profile';home.mkdir()
        self.env=dict(os.environ,CFFIXED_USER_HOME=str(home))

    def call(self,binary,*args,ok=True):
        result=subprocess.run([binary,*args],env=self.env,capture_output=True,timeout=60)
        self.assertEqual(result.returncode==0,ok,result.stderr.decode(errors='replace'))

    def check_epub(self,path):
        if not os.environ.get('EPUBCHECK_JAR'):return
        r=subprocess.run([os.environ.get('JAVA','java'),'-jar',os.environ['EPUBCHECK_JAR'],path],
                         capture_output=True,text=True,timeout=90)
        self.assertEqual(r.returncode,0,r.stdout+r.stderr)

    def cli(self,src,dest,*args):
        before=src.read_bytes()
        self.call(APP,'--epub',src,dest,*args)
        self.assertEqual(src.read_bytes(),before)

    def fixture(self,src,dest,mode,ok=True):
        before=src.read_bytes()
        self.call(fixture_binary,src,dest,'1',mode,ok=ok)
        self.assertEqual(src.read_bytes(),before)

    @unittest.skipUnless(fixture_binary.is_file(),"fixture executable not built")
    def test_epub3_targeted_primary_refinements(self):
        src=self.root/'epub3.epub';synthetic(src,3)
        source=metadata(src)
        for mode,author,title in [('epub-edit-author',True,False),('epub-edit-title',False,True),('epub-edit-both',True,True)]:
            out=self.root/(mode+'.epub')
            self.fixture(src,out,mode)
            md=metadata(out)
            self.assertEqual(byid(md,'author').text,NEW_AUTHOR if author else 'First Author')
            self.assertEqual(byid(md,'title').text,NEW_TITLE if title else 'Old Title')
            for uid,changed in [('author',author),('title',title)]:
                for kind in ('file-as','alternate-script'):
                    before=refined(source,uid,kind);after=refined(md,uid,kind)
                    self.assertEqual(list(map(record,after)),[] if changed else list(map(record,before)))
            self.assertEqual(bool(byid(md,'a-sort') is not None),not author)
            self.assertEqual(bool(byid(md,'a-sort-alt') is not None),not author)
            for uid,kind in [('author','role'),('author','display-seq'),('coauthor','file-as'),
                             ('coauthor','alternate-script'),('coauthor','role'),('title','title-type'),
                             ('subtitle','title-type'),('illustrator','role')]:
                self.assertEqual(list(map(record,refined(md,uid,kind))),list(map(record,refined(source,uid,kind))))
            for uid in ('coauthor','illustrator','subtitle'):
                self.assertEqual(record(byid(md,uid)),record(byid(source,uid)))
            self.assertNotEqual(date(md),OLD)
            self.assertEqual(refined(md,'c','dcterms:modified')[0].text,RESOURCE)
            self.check_epub(out)
            again=self.root/(mode+'-again.epub')
            self.fixture(out,again,mode)
            self.assertEqual(out.read_bytes(),again.read_bytes())
        dest=self.root/'existing.epub';dest.write_bytes(b'UNCHANGED')
        self.fixture(src,dest,'epub-edit-blank',ok=False)
        self.assertEqual(dest.read_bytes(),b'UNCHANGED')

    @unittest.skipUnless(fixture_binary.is_file(),"fixture executable not built")
    def test_epub2_author_sort_and_roles(self):
        src=self.root/'epub2.epub';out=self.root/'epub2-edited.epub'
        synthetic(src,2)
        self.fixture(src,out,'epub-edit-author')
        before=metadata(src);after=metadata(out)
        old=before.findall(DC+'creator');new=after.findall(DC+'creator')
        self.assertEqual([x.text for x in new],['Keep Illustrator',NEW_AUTHOR,'Keep Coauthor'])
        self.assertEqual(ET.tostring(old[0]),ET.tostring(new[0]))
        self.assertEqual(ET.tostring(old[2]),ET.tostring(new[2]))
        self.assertEqual(new[1].get(OPF+'role'),'aut')
        self.assertIsNone(new[1].get(OPF+'file-as'))
        self.assertEqual(ET.tostring(before.find(DC+'date')),ET.tostring(after.find(DC+'date')))
        self.assertFalse(after.findall(OPF+'meta'))
        self.check_epub(out)
        again=self.root/'epub2-again.epub';self.fixture(out,again,'epub-edit-author')
        self.assertEqual(again.read_bytes(),out.read_bytes())

    def test_modern_only_existing_cover_is_noop_but_changed_cover_gets_compatibility_metadata(self):
        src=self.root/'modern-only.epub'
        cover=self.root/'unchanged.png';cover.write_bytes(png())
        make(src,{'cover.png':cover.read_bytes()})
        with zipfile.ZipFile(src) as z:d={n:z.read(n) for n in z.namelist()}
        d['book.opf']=d['book.opf'].replace(b'<item id="p0"',b'<item properties="cover-image" id="p0"')
        write(src,d)
        self.check_epub(src)
        same=self.root/'same.epub'
        self.cli(src,same,'--cover',cover)
        self.assertEqual(same.read_bytes(),src.read_bytes())
        self.assertEqual(date(metadata(same)),OLD)
        self.assertIsNone(metadata(same).find(OPF+'meta[@name="cover"]'))
        self.check_epub(same)

        other=self.root/'different.png';other.write_bytes(noise(13,12,8))
        changed=self.root/'changed.epub'
        self.cli(src,changed,'--cover',other)
        self.assertNotEqual(date(metadata(changed)),OLD)
        with zipfile.ZipFile(changed) as z:
            opf=ET.fromstring(z.read('book.opf'))
            legacy=opf.find('.//'+OPF+'meta[@name="cover"]')
            modern=opf.find('.//'+OPF+'item[@properties="cover-image"]')
            self.assertIsNotNone(legacy)
            self.assertIsNotNone(modern)
            self.assertEqual(legacy.get('content'),modern.get('id'))
            self.assertNotEqual(modern.get('id'),'p0')
            self.assertEqual(z.read(modern.get('href')),other.read_bytes())
        self.check_epub(changed)

    def test_publication_timestamp_for_reflow_cover_image_and_noop(self):
        def prepare(src,make_book):
            make_book()
            with zipfile.ZipFile(src) as z:d={n:z.read(n) for n in z.namelist()}
            d['book.opf']=add_refined_date(d['book.opf'])
            write(src,d)
        cover=self.root/'cover.png';cover.write_bytes(png())
        cases=[
            ('reflow',lambda src:epub(src,'<p>First line.</p><p>Second line.</p>'),()),
            ('cover',lambda src:make(src,{}),('--cover',cover)),
            ('image',lambda src:make(src,{'a.png':noise(42,1600,800)}),())
        ]
        for name,build,opts in cases:
            src=self.root/(name+'.epub');out=self.root/(name+'-out.epub')
            prepare(src,lambda:build(src))
            self.cli(src,out,*opts)
            md=metadata(out)
            self.assertNotEqual(date(md),OLD,name)
            self.assertEqual(refined(md,'c','dcterms:modified')[0].text,RESOURCE)
            self.check_epub(out)
            again=self.root/(name+'-again.epub');self.cli(out,again)
            self.assertEqual(out.read_bytes(),again.read_bytes(),name)
        # Selecting the identical Folio cover again should be a no-op, not
        # a new archive/timestamp just because a cover file was supplied.
        again_cover=self.root/'cover-same.epub'
        self.cli(self.root/'cover-out.epub',again_cover,'--cover',cover)
        self.assertEqual(again_cover.read_bytes(),(self.root/'cover-out.epub').read_bytes())

        # Imported metadata may order attributes differently than Folio.
        # Selecting the existing cover is still a semantic and byte no-op.
        imported=self.root/'imported-cover.epub'
        make(imported,{'cover.png':cover.read_bytes()})
        with zipfile.ZipFile(imported) as z:d={n:z.read(n) for n in z.namelist()}
        d['book.opf']=d['book.opf'].replace(b'<item id="p0"',b'<item properties="cover-image" id="p0"').replace(
            b'</metadata>',b'<meta name="cover" content="p0"/></metadata>')
        write(imported,d)
        result=self.root/'imported-same.epub'
        self.cli(imported,result,'--cover',cover)
        self.assertEqual(imported.read_bytes(),result.read_bytes())
        self.assertEqual(date(metadata(result)),OLD)
        self.check_epub(result)

        webp=self.root/'webp.epub'
        make(webp,{'art.webp':base64.b64decode(WEBP[(1201,True)])})
        with zipfile.ZipFile(webp) as z:d={n:z.read(n) for n in z.namelist()}
        d['book.opf']=add_refined_date(d['book.opf'].replace(b'media-type="image/jpeg"',b'media-type="image/webp"'))
        write(webp,d)
        result=self.root/'webp-out.epub';self.cli(webp,result)
        self.assertNotEqual(date(metadata(result)),OLD)
        self.assertEqual(refined(metadata(result),'c','dcterms:modified')[0].text,RESOURCE)
        with zipfile.ZipFile(result) as z:self.assertNotIn('art.webp',z.namelist())
        self.check_epub(result)

        dedup=self.root/'duplicates.epub'
        raw=noise(12,1080,1080)
        prepare(dedup,lambda:make(dedup,{f'a{i}.png':raw for i in range(6)}))
        result=self.root/'duplicates-out.epub';self.cli(dedup,result)
        self.assertLessEqual(result.stat().st_size,24000000)
        self.assertNotEqual(date(metadata(result)),OLD)
        self.assertEqual(refined(metadata(result),'c','dcterms:modified')[0].text,RESOURCE)
        self.check_epub(result)

        source=self.root/'noop.epub';make(source,{})
        out=self.root/'noop-out.epub';self.cli(source,out)
        self.assertEqual(out.read_bytes(),source.read_bytes())
        with zipfile.ZipFile(source,'a') as z:
            z.writestr('META-INF/pad.bin',b'0'*25000000,compress_type=0)
        packed=self.root/'packed.epub';self.cli(source,packed)
        self.assertLessEqual(packed.stat().st_size,24000000)
        self.assertEqual(date(metadata(packed)),OLD)


if __name__=='__main__':unittest.main()
