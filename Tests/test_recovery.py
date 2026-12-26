import collections,os,pathlib,subprocess,tempfile,zipfile
from xml.etree import ElementTree as ET
root=pathlib.Path(__file__).resolve().parents[1]
bin=pathlib.Path(os.environ.get("FOLIO_FIXTURE_BINARY",str(root/"build/FolioFixture")))
def execute(names,rounds,mode):
 with tempfile.TemporaryDirectory() as d:
  p=pathlib.Path(d);i=p/"input.html";o=p/"book"
  tags=''.join(f'<img src="https://host-{n%2}.invalid/{v}" alt="{n}">' for n,v in enumerate(names))
  i.write_text('<html><head><title>Test</title></head><body><div id="preface"><h2 class="toc-heading">Preface</h2><p class="message"><a href="https://archiveofourown.org/works/123">Origin</a></p><div class="meta"><h1>Test</h1><div class="byline">Author</div></div></div><div id="chapters" class="userstuff"><div class="userstuff">'+tags+'</div></div></body></html>')
  r=subprocess.run([bin,i,o,str(rounds),mode],capture_output=True,text=True,timeout=22)
  counts=[];active=collections.Counter();max_host=max_total=0;attempts=collections.Counter();waves=[]
  for l in r.stdout.splitlines():
   a,n,j,host=l.split()
   if a=="wave":waves.append((int(n),int(j),int(host)));continue
   if a=="start":
    active[host]+=1
    if host=="media.invalid":attempts[n]+=1
   else:active[host]-=1
   max_host=max(max_host,active[host]);max_total=max(max_total,sum(active.values()))
  for f in sorted(p.glob("*.epub")):
   with zipfile.ZipFile(f) as z:
    assert z.testzip() is None
    h=ET.fromstring(z.read("EPUB/chapter-0001.xhtml"))
    counts.append(sum(1 for n in h.iter() if n.tag.endswith("}img")))
  return r,counts,attempts,waves,max_host,max_total
def main():
 names=["first","flaky","manual","blocked","denied","missing","late","throttle","manual"]
 r,c,a,w,host,total=execute(names,4,"online");assert r.returncode==0,r.stderr
 assert c==[4,4,6,6],(c,a,w)
 assert a=={"first":1,"flaky":2,"manual":6,"blocked":1,"denied":4,"missing":4,"late":1,"throttle":2},a
 assert host<=2 and total<=3 and total>=2,(host,total)
 assert all(row[1] for row in w),w
 r,c,a,w,host,total=execute(names,2,"offline");assert r.returncode==0 and c==[0,0] and not a and all(not row[1] for row in w)
 r,c,a,w,host,total=execute(["blocked"],2,"online");assert r.returncode==0 and c==[0,0] and a=={"blocked":1} and all(not row[1] for row in w),(r.stderr,c,a,w)
 r,c,a,w,host,total=execute(names,1,"cancel");assert r.returncode==3 and not c,(r.returncode,c,r.stderr)
 r,c,a,w,_,_=execute(["missing"],7,"online")
 assert r.returncode==0 and a["missing"]==7 and len(c)==7 and all(row[1] for row in w),(r.stderr,c,a,w)
 print("Persistent missing image: 7 waves OK")
 print("Recovery: 4 manual waves incl. in-job success retention, gapped slots, one auto retry + Retry-After, no auto deny, blocked never repeated, de-dupe, max 3 total/2 converged host, zero offline requests, cancel without output.")
if __name__=="__main__":main()
