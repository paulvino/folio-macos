import os
import xml.etree.ElementTree as ET
import random
import struct
import subprocess
import tempfile
import zlib
import zipfile
from pathlib import Path

PNG=b"\x89PNG\r\n\x1a\n"
GLYPHS=("1110111010011100111","1000010010010100101","1100010010010100101","1000010010010100101","1000111011111100111")
# 19 narrow glyph columns, six source pixels per dot.
W,H=2400,2200
LEFT,TOP,DOT=700,510,6

def chunk(tag,data):
 return struct.pack(">I",len(data))+tag+data+struct.pack(">I",zlib.crc32(tag+data)&0xffffffff)

def generate():
 rng=random.Random(137)
 comp=zlib.compressobj(5)
 blobs=[]
 for y in range(H):
  row=bytearray(rng.randbytes(W*4))
  for x in range(W):
   i=x*4
   jitter=row[i]%17-8
   row[i:i+4]=bytes((max(0,min(255,60+x*120//W+jitter)),max(0,min(255,70+y*110//H+jitter)),130+jitter,84 if y>1800 else 255))
  if TOP<=y<TOP+len(GLYPHS)*DOT:
   for j,cell in enumerate(GLYPHS[(y-TOP)//DOT]):
    if cell=="1": row[(LEFT+j*DOT)*4:(LEFT+(j+1)*DOT)*4]=b"\x09\x0A\x0B\xFF"*DOT
  blobs.append(comp.compress(b"\0"+row))
 blobs.append(comp.flush())
 return PNG+chunk(b"IHDR",struct.pack(">IIBBBBB",W,H,8,6,0,0,0))+chunk(b"IDAT",b"".join(blobs))+chunk(b"IEND",b"")

def png_samples(data,points):
 assert data[:8]==PNG
 w,h,depth,c,_,_,interlace=struct.unpack(">IIBBBBB",data[16:29])
 assert depth==8 and c==6 and interlace==0,(w,h,depth,c,interlace)
 pieces=[]; off=8
 while off<len(data):
  n=struct.unpack_from(">I",data,off)[0];t=data[off+4:off+8]
  if t==b"IDAT": pieces.append(data[off+8:off+8+n])
  off+=12+n
 raw=zlib.decompress(b"".join(pieces)); stride=w*4
 prev=bytearray(stride); samples={}
 coords=[(label,int(x*w/W),int(y*h/H)) for label,x,y in points]
 wanted={}
 for label,x,y in coords: wanted.setdefault(y,[]).append((label,x))
 for y in range(max(wanted)+1):
  offset=(stride+1)*y;ft=raw[offset];row=bytearray(raw[offset+1:offset+1+stride])
  assert 0<=ft<=4
  for i in range(stride) if ft else ():
   a=row[i-4] if i>=4 else 0;b=prev[i];c=prev[i-4] if i>=4 else 0
   if ft==1: f=a
   elif ft==2: f=b
   elif ft==3: f=(a+b)//2
   else:
    t=a+b-c;pa,pb,pc=abs(t-a),abs(t-b),abs(t-c)
    f=a if pa<=pb and pa<=pc else b if pb<=pc else c
   row[i]=(row[i]+f)&255
  for label,x in wanted.get(y,()): samples[label]=tuple(row[x*4:x*4+4])
  prev=row
 return w,h,samples

def main():
 app=Path(os.environ.get("FOLIO_BINARY",str(Path(__file__).resolve().parents[1]/"dist"/"Folio.app"/"Contents"/"MacOS"/"Folio")))
 raw=generate(); assert len(raw)>1024*1024
 with tempfile.TemporaryDirectory(prefix="folio-raster-detail-") as directory:
  f=Path(directory);(f/"gradient.png").write_bytes(raw)
  (f/"book.html").write_text('''<html><head><title>Generated detail test</title></head><body><div id="preface"><h2 class="toc-heading">Preface</h2><p class="message"><a href="https://archiveofourown.org/works/123">Source</a></p><div class="meta"><h1>Generated detail test</h1><div class="byline">by Test</div></div></div><div id="chapters" class="userstuff"><div class="userstuff"><img src="gradient.png" alt="text pattern and transparent gradient" /></div></div></body></html>''')
  subprocess.run([app,"--convert",f/"book.html",f/"book.epub","--cover",f/"gradient.png"],check=True,capture_output=True)
  with zipfile.ZipFile(f/"book.epub") as zip:
   print("Synthetic lossless PNG gradient+glyph input",len(raw),"bytes",W,H)
   opf=ET.fromstring(zip.read("EPUB/content.opf"))
   cover=[i.get("href") for i in opf.iter("{http://www.idpf.org/2007/opf}item") if i.get("properties")=="cover-image"]
   assert len(cover)==1
   for name in ("EPUB/asset-00001.png","EPUB/"+cover[0]):
    out=zip.read(name)
    w,h,s=png_samples(out,[("stroke",LEFT+DOT//2,TOP+DOT//2),("paper",LEFT+DOT*3+DOT//2,TOP+DOT//2),("dark",500,1100),("light",1700,1100),("alpha",1200,2010)])
    assert abs(w/h-W/H)<0.004,(w,h)
    assert 0.5*W<=w and w<=1200 and h<=1200 and len(out)<len(raw)
    assert sum(s["stroke"][:3])+100<sum(s["paper"][:3]),s
    assert s["light"][0]-s["dark"][0]>35,s
    assert all(s[k][3]==255 for k in ("stroke","paper","dark","light")),s
    assert abs(s["alpha"][3]-84)<=1,s
    print(name,len(out),"bytes",f"{w}x{h}","contrast sum",sum(s["paper"][:3])-sum(s["stroke"][:3]),"alpha",s["alpha"][3])
if __name__=="__main__":main()
