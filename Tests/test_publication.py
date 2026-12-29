"""Offline publication round trips. No renderer and no external fetches."""
import os, posixpath, struct, subprocess, tempfile, zipfile, zlib
from pathlib import Path
from urllib.parse import unquote
from xml.etree import ElementTree as ET

binary = Path(os.environ.get("FOLIO_BINARY", "dist/Folio.app/Contents/MacOS/Folio")).resolve()
package = "Книга/OPS/book.opf"
chapter = "Книга/OPS/text/начало.xhtml"
art = "Книга/images/рис 1.png"
nav = "Книга/OPS/nav.xhtml"
ncx = "Книга/OPS/toc.ncx"
font = "Книга/OPS/font.otf"
html = '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>T</title></head><body>'

def png(w, h):
    def chunk(t, data):
        return struct.pack('>I',len(data))+t+data+struct.pack('>I',zlib.crc32(t+data))
    raw = (b'\0'+bytes([70,120,190,128])*w)*h
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))
            +chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b''))

def fixture(version, shared, wrapper=False):
    v3 = version == 3
    legacy = '<meta name="cover" content="art"/>' if shared else ''
    prop = ' properties="cover-image"' if shared and v3 else ''
    navigation = '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' if v3 else ''
    page = '<item id="cover-page" href="cover.xhtml" media-type="application/xhtml+xml"/>' if wrapper else ''
    ref = '<itemref idref="cover-page"/>' if wrapper else ''
    guide = '<guide><reference type="cover" title="Cover" href="cover.xhtml"/></guide>' if wrapper else ''
    files = {
        'mimetype':'application/epub+zip',
        'META-INF/container.xml':f'<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="{package}" media-type="application/oebps-package+xml"/></rootfiles></container>',
        package:f'''<package xmlns="http://www.idpf.org/2007/opf" version="{version}.0" unique-identifier="id">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">urn:example:123</dc:identifier>
        <dc:title>Река &amp; море</dc:title><dc:language>ru</dc:language><dc:creator>Автор</dc:creator>{legacy}
        </metadata><manifest>{navigation}{page}
        <item id="text" href="text/начало.xhtml" media-type="application/xhtml+xml"/>
        <item id="notes" href="notes.xhtml" media-type="application/xhtml+xml"/>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="art" href="../images/рис%201.png" media-type="image/png"{prop}/>
        <item id="css" href="style.css" media-type="text/css"/>
        <item id="font" href="font.otf" media-type="application/vnd.ms-opentype"/>
        <item id="extra" href="other.bin" media-type="application/x-example"/>
        </manifest><spine toc="ncx">{ref}<itemref idref="text"/><itemref idref="notes" linear="no"/></spine>{guide}</package>''',
        chapter:html+'''<h1 id="h">Начало</h1><span epub:type="pagebreak" id="p1" title="1"/>
        <figure><img src="../../images/рис%201.png" alt="Река"/><figcaption>Подпись</figcaption></figure>
        <a id="back" epub:type="noteref" href="../notes.xhtml#fn">1</a>
        <a href="https://example.invalid/">external</a></body></html>''',
        'Книга/OPS/notes.xhtml':html+'<aside epub:type="footnote" id="fn">Текст <a href="text/начало.xhtml#back">Назад</a></aside></body></html>',
        ncx:'''<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>Река</text></docTitle>
        <navMap><navPoint id="n" playOrder="1"><navLabel><text>Начало</text></navLabel><content src="text/начало.xhtml#h"/></navPoint></navMap>
        <pageList><pageTarget id="pg" type="normal" value="1" playOrder="2"><navLabel><text>1</text></navLabel><content src="text/начало.xhtml#p1"/></pageTarget></pageList></ncx>''',
        art:png(300,480), font:b'opaque font bytes',
        'Книга/OPS/style.css':'p{margin:2em;text-indent:0} @font-face {font-family:a;src:url(font.otf)}',
        'Книга/OPS/other.bin':b'\x00\x01',
        'META-INF/encryption.xml':'''<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><EncryptedData xmlns="http://www.w3.org/2001/04/xmlenc#"><EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/><CipherData><CipherReference URI="Книга/OPS/font.otf"/></CipherData></EncryptedData></encryption>'''
    }
    if v3:
        files[nav] = html+'''<nav epub:type="toc"><ol><li><a href="text/начало.xhtml#h">Начало</a></li></ol></nav>
        <nav epub:type="page-list"><ol><li><a href="text/начало.xhtml#p1">1</a></li></ol></nav></body></html>'''
    if wrapper:
        files['Книга/OPS/cover.xhtml'] = html+'<img src="../images/рис%201.png" alt="Cover"/></body></html>'
    return {k:v.encode() if isinstance(v,str) else v for k,v in files.items()}

def write(files):
    with zipfile.ZipFile(src,'w') as z:
        for path,data in files.items():
            z.writestr(path,data,compress_type=0 if path=='mimetype' else 8)

def run(*opts, ok=True, dest=None):
    target = dest or out
    before = src.read_bytes()
    result = subprocess.run([binary,'--epub',src,target,*opts],capture_output=True,timeout=12)
    assert src.read_bytes()==before
    assert (result.returncode==0 if ok else result.returncode>0), (opts,result.stderr)
    if not ok:
        assert dest or not out.exists()
        return
    with zipfile.ZipFile(out) as z:
        assert z.namelist()[0]=='mimetype' and not z.getinfo('mimetype').compress_type
        assert z.testzip() is None
        files = {path:z.read(path) for path in z.namelist()}
    if not opts: assert out.read_bytes()==before
    out.unlink()
    return files

def resolve(path, ref):
    return posixpath.normpath(posixpath.join(posixpath.dirname(path),unquote(ref)))

def links(files):
    result = []
    for path in sorted(files):
        if not path.endswith(('.ncx','.xhtml')): continue
        for n in ET.fromstring(files[path]).iter():
            ref = n.get('href') or n.get('src')
            if not ref or ':' in ref: continue
            relative,_,anchor = ref.partition('#')
            target = resolve(path,relative) if relative else path
            assert target in files, target
            if anchor:
                assert ET.fromstring(files[target]).find(f".//*[@id='{anchor}']") is not None
            if not path.endswith('/cover.xhtml'): result.append((path,ref))
    return result

def verify(original, result, assigned, wrapper):
    for path,data in original.items():
        if path==package or (wrapper and assigned and path.endswith('/cover.xhtml')): continue
        assert result[path]==data,path
    assert links(original)==links(result)
    opf = ET.fromstring(result[package])
    assert ET.tostring(opf.find('{*}spine')) == ET.tostring(ET.fromstring(original[package]).find('{*}spine'))
    items = {n.get('id'):n for n in opf.findall('.//{*}item')}
    for n in items.values(): assert resolve(package,n.get('href')) in result
    legacy = [n.get('content') for n in opf.findall('.//{*}meta') if n.get('name')=='cover']
    modern = [uid for uid,n in items.items() if 'cover-image' in n.get('properties','').split()]
    assert len(legacy)==int(assigned)
    assert modern==(legacy if opf.get('version')=='3.0' else [])
    if assigned:
        image = resolve(package,items[legacy[0]].get('href'))
        assert result[image][25]==6
        if wrapper:
            path='Книга/OPS/cover.xhtml'
            assert resolve(path,ET.fromstring(result[path]).find('.//{*}img').get('src'))==image
    else:
        assert opf.find(".//{*}reference[@type='cover']") is None

def overlapping_descriptor(files):
    # The last ten descriptor bytes also form a valid stored local header:
    # PK 03 04, version 20, UTF-8, method 0. Both records validate in isolation.
    payload = bytes(2044)+struct.pack('<I',10756)
    assert zlib.crc32(payload) >> 16 == 0x4b50
    packed = 0x140304
    # Empty stored DEFLATE blocks, three fixed empty blocks and a final stored block.
    pad, remainder = divmod(packed-len(payload)-9,5)
    assert remainder == 0
    stream = b'\0\0\0\xff\xff'*pad+b'\x02\x08\x20\x40\x00'+struct.pack('<HH',2048,65535-2048)+payload
    assert zlib.decompress(stream,-15)==payload
    write(files)
    with zipfile.ZipFile(src,'a') as z:
        z.writestr('padding',payload,compress_type=8)
        z.writestr('tail',b'x')
        first,second = z.infolist()[-2:]
        directory = z.start_dir
    raw = bytearray(src.read_bytes())
    start = first.header_offset
    old = second.header_offset
    assert first.compress_type == 8 and second.compress_type == 0
    raw[start+6] |= 8
    raw[start+14:start+26] = bytes(12)
    struct.pack_into('<HH',raw,old+4,20,0x800)
    data = raw[:start+30+len(first.filename)]+stream+struct.pack('<H',first.CRC & 65535)+raw[old:]
    shift = len(data)-len(raw)
    pos = directory+shift
    while data[pos:pos+4]==b'PK\x01\x02':
        offset = struct.unpack_from('<I',data,pos+42)[0]
        if offset == start:
            data[pos+8] |= 8
            struct.pack_into('<I',data,pos+20,packed)
        if offset == old:
            struct.pack_into('<H',data,pos+8,0x800)
            struct.pack_into('<I',data,pos+42,old+shift)
        pos += 46+sum(struct.unpack_from('<HHH',data,pos+28))
    struct.pack_into('<I',data,pos+16,directory+shift)
    src.write_bytes(data)
    run(ok=False)

def descriptor_cases():
    files = fixture(3,False)
    write(files)
    with zipfile.ZipFile(src) as z:
        records = z.infolist()
        directory = z.start_dir
    raw = bytearray(src.read_bytes())
    # Insert a descriptor immediately before the next local header.
    entry = records[1]
    local = entry.header_offset
    boundary = records[2].header_offset
    central = directory
    for item in records:
        if item == entry:
            raw[central+8] |= 8
            descriptor = raw[central+16:central+28]
        central += 46+len(item.filename.encode())
    raw[local+6] |= 8
    raw[local+14:local+26] = bytes(12)

    def insert(data):
        result = raw[:boundary]+data+raw[boundary:]
        pos = directory+len(data)
        for item in records:
            if item.header_offset >= boundary:
                struct.pack_into('<I',result,pos+42,item.header_offset+len(data))
            pos += 46+len(item.filename.encode())
        struct.pack_into('<I',result,pos+16,directory+len(data))
        src.write_bytes(result)

    signed = b'PK\x07\x08'+descriptor
    for valid in (signed, descriptor):
        insert(valid)
        assert run()==files
    existing = Path(work)/'existing.epub'
    existing.write_bytes(b'keep')
    for label, bad in [('CRC',0),('packed',4),('size',8),('missing',b''),
                       ('short',signed[:8]),('truncated',descriptor[:-1])]:
        if isinstance(bad,int):
            changed = descriptor.copy()
            changed[bad] ^= 1
            bad = b'PK\x07\x08'+changed
        insert(bad)
        print('descriptor rejection:',label,flush=True)
        run(ok=False)
        run(ok=False,dest=existing)
        assert existing.read_bytes()==b'keep'
    print('descriptor rejection: overlapping local header',flush=True)
    overlapping_descriptor(files)
    run(ok=False,dest=existing)
    assert existing.read_bytes()==b'keep'

with tempfile.TemporaryDirectory() as work:
    src,out,local = [Path(work)/name for name in ('вход.epub','out.epub','local.png')]
    descriptor_cases()
    local.write_bytes(png(80,90))
    for version in (2,3):
        for shared,wrapper in [(False,False),(True,False),(True,True)]:
            files=fixture(version,shared,wrapper)
            write(files)
            assert run()==files
            verify(files,run('--no-cover'),False,wrapper)
            verify(files,run('--cover',local),True,wrapper)
            selected = run('--picture','1')
            verify(files,selected,True,wrapper)
            assert selected.keys()==files.keys()
            write(selected)
            assert run()==selected
    # EPUB 3 with nav only and no pagination anywhere.
    sparse = fixture(3,False)
    del sparse[ncx]
    sparse[package]=sparse[package].replace(b' toc="ncx"',b'').replace(
        b'<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',b'')
    sparse[nav]=sparse[nav].split(b'<nav epub:type="page-list"')[0]+b'</body></html>'
    sparse[chapter]=sparse[chapter].replace(b'<span epub:type="pagebreak" id="p1" title="1"/>',b'')
    write(sparse)
    result = run('--cover', local)
    verify(sparse,result,True,False)
    assert ncx not in result and b'page-list' not in result[nav]
    write(files)
    converted = run('--cover', Path('Tests/cover.avif'))
    assert any(path.endswith(('.jpg','.png')) for path in converted.keys()-files.keys())
    huge = Path(work)/'oversized.png'
    huge.write_bytes(png(16001,1))
    run('--cover', huge,ok=False)
    write({**files,art:huge.read_bytes()})
    run('--picture','1',ok=False)
    write({**files,'META-INF/com.apple.ibooks.display-options.xml':
        b'<display_options><platform name="*"><option name="fixed-layout">true</option></platform></display_options>'})
    run(ok=False)
    write(files)
    with zipfile.ZipFile(src,'a') as z:
        link=zipfile.ZipInfo('link')
        link.external_attr=0o120777 << 16
        z.writestr(link,'../outside')
    run(ok=False)
    write(files)
    damaged=bytearray(src.read_bytes())
    pos=damaged.index(b'PK\x01\x02')
    struct.pack_into('<I',damaged,pos+24,65*1024*1024)
    struct.pack_into('<I',damaged,22,65*1024*1024)
    src.write_bytes(damaged)
    run(ok=False)
    write(files)
    damaged=bytearray(src.read_bytes())
    damaged[14]^=1
    damaged[damaged.index(b'PK\x01\x02')+16]^=1
    src.write_bytes(damaged)
    run(ok=False)
    write(files)
    run('--no-cover',ok=False,dest=src)
    out.hardlink_to(src)
    run('--cover',local,ok=False,dest=out)
    out.unlink()
    run('--download-images',ok=False)
    run('--picture','999',ok=False)
    for path in ('../escape','/abs','a/../b','a\\b','META-INF/rights.xml','META-INF/signatures.xml','META-INF/license.lcpl'):
        write({**files,path:b'x'})
        run(ok=False)
    for path,a,b in [(package,b'image/png',b'video/mp4'),(package,b'</metadata>',b'<meta property="rendition:layout">pre-paginated</meta></metadata>'),
                     (chapter,b'<h1',b'<script/><h1'),('META-INF/encryption.xml',b'embedding',b'unknown'),
                     ('META-INF/encryption.xml',b'font.otf',b'notes.xhtml'),
                     ('META-INF/container.xml',b'</rootfiles>',b'<rootfile/></rootfiles>'),
                     (package,b'idref="text"',b'idref="absent"'),(package,b'<package ',b'<!DOCTYPE package [<!ENTITY x SYSTEM "file:///etc/hosts">]><package ')]:
        data=files[path].replace(a,b)
        write({**files,path:data})
        run(ok=False)
    write(files)
    src.write_bytes(src.read_bytes()[:-9])
    run(ok=False)
    src.write_bytes(b'not a zip')
    run(ok=False)
print('EPUB 2/3: byte preservation, spine, anchors, NCX, page lists, covers, font obfuscation and rejection cases OK')

# Generated style names are local to a book. Quotes and notes deliberately
# share the same style as the chapter text.
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    src = root/'石.версия.2 – Folio.EPUB'
    out = root/'copy.epub'
    passage = 'В полдень у маленькой пристани остановился первый за всю неделю пассажирский теплоход.'
    body = f'''<h1 id="h">Начало</h1><span id="p1"/><span id="back"/>
    <div class="userstuff4"><p class="calibre55" id="a" style="color:navy;text-indent:0!important;margin:2em!important">Раз <em xml:lang="fr">deux</em></p>
    <p class="calibre55">&#160;</p><p class="calibre55"><a href="#a">Три</a></p>
    <p class="calibre55"/><p class="calibre55"/><p class="calibre55">Четыре</p>
    <p class="calibre55" dir="ltr" xml:lang="ru">{passage}<br/><br/><b>Потом</b> он отчалил.</p>
    <hr/><p class="calibre55">Строка<br/>Строка</p>
    <p class="calibre55" style="text-align:center">Пауза</p>
    <p class="calibre55" epub:type="subtitle">Подзаголовок</p>
    <blockquote><p class="calibre55">Цитата</p></blockquote>
    <figure><img src="../../images/рис%201.png" alt="Река"/><figcaption>Подпись</figcaption></figure>
    <ul><li><p>Список</p></li></ul><p class="message">Конец</p></div>'''
    for version in (2,3):
        files=fixture(version,True)
        files[chapter]=(html+body+'</body></html>').encode()
        write(files)
        for target in (src,root/'link.epub'):
            if target!=src: os.link(src,target)
            run(ok=False,dest=target)
            if target!=src: target.unlink()
        subprocess.run([binary,'--epub',src,out],check=True)
        with zipfile.ZipFile(out) as z:
            result={k:z.read(k) for k in z.namelist()}
        assert {k for k in files if files[k]!=result[k]}=={chapter}
        assert links(files)==links(result)
        doc=ET.fromstring(result[chapter])
        assert ''.join(doc.itertext()).replace('\xa0','')==''.join(ET.fromstring(files[chapter]).itertext()).replace('\xa0','')
        ps=doc.findall('.//{*}p')
        assert [i for i,n in enumerate(ps) if 'text-indent:1em!important' in n.get('style','')]==[0,1,3,4,5]
        assert ps[0].get('style').startswith('color:navy;') and ps[2].text is None
        assert ps[4].attrib==ps[5].attrib and ps[5].get('dir')=='ltr'
        assert len(doc.findall('.//{*}br'))==len(doc.findall('.//{*}hr'))==1
        again=root/'again.epub'
        subprocess.run([binary,'--epub',out,again],check=True)
        assert out.read_bytes()==again.read_bytes()
        out.unlink()
        again.unlink()
print('EPUB prose, structural exceptions, paired breaks, same-file protection and repeat OK')

# Wrappers may carry arbitrary publisher classes. Structural exceptions retain
# their styles even when all other paragraphs share the same competing CSS.
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    src = root/'Тетрадь.四.epub'
    out = root/'reflow.epub'
    repeat = root/'repeat.epub'
    for chapter_type in (' epub:type="chapter"', '', ' role="doc-chapter"'):
        files = fixture(3, True)
        head = html.replace('<body>', '''<style>.outer #h ~ article p {margin:2em!important;text-indent:0!important}</style>
            <body class="outer paper">''')
        story = f'''<section{chapter_type}><h2 id="h">Маяк</h2><article class="sheet-9">
            <div class="column-flow"><p id="back">Высоко над морем горел <em>фонарь</em>.</p>
            <p>&#160;</p><p style="margin:3em!important;text-indent:0!important">Шел снег.</p>
            <p><br/></p><p>Залив затих.</p><hr id="pause"/><p id="p1">Затем рассвело.</p></div>
            <div class="verse-2"><p>Строка</p><p>Другая строка</p></div>
            <div class="ornament"><p>Знак</p><p>Еще один</p></div>
            <div epub:type="footnote"><p>Сноска</p><p>Сноска</p></div>
            <blockquote><p>Речь</p><p>Ответ</p></blockquote>
            <div style="text-align:  right"><p>Дата</p><p>Подпись</p></div>
            <div class="userstuff8"><p class="calibre42"><br/>Берег.</p>
            <p class="calibre42"><em><br class="calibre6"/>След.</em></p>
            <p class="calibre42"><b><br/></b>Туман.</p>
            <p class="calibre42"><br id="anchor"/>Якорь.</p>
            <p class="calibre42"><br/>Ветер<br/>и вода.</p>
            <p class="calibre42">Лед.<br/>Соль.</p></div>
            </article></section>'''
        files[chapter] = (head+story+'</body></html>').encode()
        write(files)
        subprocess.run([binary,'--epub',src,out],check=True)
        with zipfile.ZipFile(out) as z:
            assert all(z.read(k)==v for k,v in files.items() if k!=chapter)
            doc=ET.fromstring(z.read(chapter))
        paragraphs=doc.findall('.//{*}p')
        assert len(paragraphs)==20
        assert [i for i,n in enumerate(paragraphs) if 'text-indent:1em!important' in n.get('style','')]==[0,1,2,3,14,15,16]
        assert paragraphs[1].get('style').startswith('margin:3em!important;text-indent:0!important;')
        assert doc.find('.//*[@id="pause"]') is not None
        assert doc.find('.//*[@id="anchor"]') is not None
        assert paragraphs[15].find('{*}em').text=='След.'
        assert len(doc.findall('.//{*}br'))==4
        subprocess.run([binary,'--epub',out,repeat],check=True)
        assert out.read_bytes()==repeat.read_bytes()
        out.unlink()
        repeat.unlink()
print('Chapter semantics, arbitrary wrappers, protected blocks and isolated leading breaks OK')
