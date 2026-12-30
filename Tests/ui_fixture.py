#!/usr/bin/env python3
"""Build a tiny original publication for the UI, with secondary metadata and refinements."""
import struct, zlib, math, zipfile, sys
from pathlib import Path
from test_budget import make
out=Path(sys.argv[1]); out.parent.mkdir(parents=True,exist_ok=True)
w,h=216,300
def chunk(t,d):
    return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
rows=bytearray()
for y in range(h):
    rows.append(0)
    for x in range(w):
        mix=(x+y)/(w+h)
        r,g,b=18+int(11*mix),49+int(29*mix),74+int(30*mix)
        if (x-169)**2+(y-47)**2<12**2: r,g,b=247,207,122
        for n in range(14):
            if abs(y-(200+3.4*n-54/(1+math.exp(-(x-106)/19))+6*math.sin(x/39)))<1:
                r,g,b=77+n*3,125+n*3,146+n*3
        rows.extend((r,g,b))
img=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(bytes(rows)))+chunk(b'IEND',b'')
make(out,{'cover-art.png':img},title='The Blue Atlas')
with zipfile.ZipFile(out) as z: files={x:z.read(x) for x in z.namelist()}
opf=files['book.opf'].decode().replace('<dc:title>The Blue Atlas</dc:title>','<dc:title id="title-alt">Atlas alternatif</dc:title><dc:title id="title-main">The Blue Atlas</dc:title><meta refines="#title-main" property="title-type">main</meta><meta refines="#title-alt" property="title-type">subtitle</meta><dc:creator id="second">A. Second</dc:creator><meta refines="#second" property="role" scheme="marc:relators">ill</meta><dc:creator id="author-main">E. Marlow</dc:creator><meta refines="#author-main" property="role" scheme="marc:relators">aut</meta><dc:publisher>Wave House</dc:publisher><dc:description>Safe original test.</dc:description>').replace('<dc:language>en</dc:language>','<dc:language>fr-CA</dc:language>')
import re
opf=re.sub(r'(<item\b[^>]*\bhref="cover-art\.png"[^>]*?)(/>)',r'\1 properties="cover-image"\2',opf)
files['book.opf']=opf.encode()
with zipfile.ZipFile(out,'w') as z:
    for k,v in files.items(): z.writestr(k,v,compress_type=0 if k=='mimetype' else 8)
