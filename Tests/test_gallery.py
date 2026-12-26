import base64, struct, subprocess, zipfile, zlib
from test_folio import Books, ET, OPF
from test_recovery import bin

def png(width, height):
    def chunk(t, data):
        return struct.pack('>I',len(data))+t+data+struct.pack('>I',zlib.crc32(t+data))
    raw = (b'\0'+bytes([70,120,190])*width)*height
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',width,height,8,2,0,0,0))
            +chunk(b'IDAT',zlib.compress(raw))+chunk(b'IEND',b''))

def run():
    book = Books()
    book.setUp()
    try:
        (book.p/'portrait.png').write_bytes(png(800,1200))
        data = base64.b64encode(png(1200,80)).decode()
        book.html('<img src="portrait.png"><img src="portrait.png">'
                  f'<img src="data:image/png;base64,{data}">'
                  '<img src="https://test.invalid/first"><img src="https://test.invalid/full" srcset="https://test.invalid/first 1200w, https://test.invalid/full 4000w">')
        result = subprocess.run([bin,book.i,book.p/'gallery','1','gallery'],
                                capture_output=True,text=True,timeout=12)
        assert not result.returncode,result.stderr
        assert result.stdout.count('start first 1 media.invalid')==1,result.stdout
        assert 'start first 2' not in result.stdout and 'start full' not in result.stdout
        assert result.stderr.splitlines()[:3]==['picture 800 1200 1','picture 1200 80 0','picture 1 1 0'],result.stderr
        with zipfile.ZipFile(book.p/'gallery-1.epub') as z:
            op=ET.fromstring(z.read('EPUB/content.opf'))
            cover=[i for i in op.iter(OPF+'item') if i.get('properties')=='cover-image']
            assert len(cover)==1 and z.read('EPUB/'+cover[0].get('href'))==png(800,1200)
            assert z.read('EPUB/chapter-0001.xhtml').count(b'<img ')==5
        print('Gallery: remote reuse, local, inline, duplicate, divider, thumbnail and EPUB cover OK')
    finally:
        book.doCleanups()

if __name__=='__main__':
    run()
