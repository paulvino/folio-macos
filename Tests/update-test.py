"""Loopback only. Run after update-build.sh on an isolated Mac with no running Folio."""
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os, subprocess as sp, tempfile, threading, time, plistlib, re, sys, hashlib

root = Path(__file__).resolve().parents[1]
domain = os.environ["FOLIO_QA_DOMAIN"]
if not re.fullmatch(r"app[.]folio[.]uitest[.][0-9A-Fa-f-]{36}", domain):
    sys.exit("Invalid QA domain")
if sp.run(["defaults","read",domain], stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode == 0:
    sys.exit("Use a fresh disposable macOS account for A/B")
qa = root/'build/qa'
work = Path(tempfile.mkdtemp(dir=qa))
key = Path((qa/'keypath').read_text().strip())/'key'
tool = key.parent/'bin/sign_update'
sign = [tool,'--ed-key-file',key]
home = work/'home'
home.mkdir()
def archive(n):
    directory = Path((qa/f'{n}.log').read_text().splitlines()[-1])
    return next(directory.glob('*.zip'))
a,b = archive(13),archive(14)
def unpack(src, dest):
    sp.run(['ditto','-x','-k',src,dest],check=True)
    return dest/'Folio.app'
app = unpack(a,work/'installed')
# Simulate the installed name used through build 21.
app = app.rename(app.with_name('Folio Beta.app'))
reference = unpack(a,work/'reference')
target = unpack(b,work/'target')
exe = app/'Contents/MacOS/Folio'
def verify(ref):
    sp.run(['codesign','--verify','--deep','--strict','--all-architectures',app],check=True)
    sp.run(['python3',root/'Release/compare.py',ref,app],check=True)
def config(path):
    return plistlib.loads((path/'Contents/Info.plist').read_bytes())
assert config(app)['CFBundleIdentifier'] == domain
for name in ['CFBundleIdentifier','SUPublicEDKey','SUFeedURL','SURequireSignedFeed','SUVerifyUpdateBeforeExtraction']:
    assert config(app)[name] == config(target)[name]
feed = b.parent/'appcast.xml'
if not feed.exists():
    sp.run(['python3',root/'Release/feed.py',tool,target,b.name,key],cwd=b.parent,check=True)
sp.run(sign+['--verify',feed],check=True)
print('WORK',work,'FEED',feed,flush=True)
original = feed.read_bytes()
xml = original[:original.index(b'</rss>')+6]+b'\n'
data = b.read_bytes()
active = original
payload = data
requests = []
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        requests.append(self.path)
        if self.path.split('?')[0] == '/appcast.xml':
            body = active
        elif self.path == '/'+b.name:
            body = payload
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Content-Type','application/xml' if body == active else 'application/zip')
        self.end_headers()
        self.wfile.write(body[:4096] if case == 'interrupted' and body == payload else body)
class Server(ThreadingHTTPServer):
    allow_reuse_address = True
def run(name):
    env = dict(os.environ,CFFIXED_USER_HOME=str(home),FOLIO_UPDATE_SCENARIO=name)
    r = sp.run([exe],env=env,capture_output=True,timeout=45)
    out = r.stderr.decode(errors='replace')
    print(name,r.returncode,out,flush=True)
    return r.returncode,out
def modified(content):
    p = work/'test.xml'
    p.write_bytes(content)
    sp.run(sign+[p],check=True)
    return p.read_bytes()
case='guards'
assert run(case)[0] == 0
assert run('prefs')[0] == 0
verify(reference)
case='offline'
rc,out = run(case)
assert rc == 4 and 'REJECT' in out
verify(reference)
server=Server(('127.0.0.1',48763),Handler)
threading.Thread(target=server.serve_forever,daemon=True).start()
for case in ['latest','old','os','arch','feed','signature','file','interrupted','install']:
    requests.clear()
    active,payload=original,data
    if case in ['latest','old']:
        active=modified(xml.replace(b'>14</sparkle:version>',b'>13</sparkle:version>' if case=='latest' else b'>12</sparkle:version>'))
    if case=='os':
        active=modified(xml.replace(b'>12.0<',b'>99.0<'))
    if case=='arch':
        active=modified(xml.replace(b'universal',b'arm64' if os.uname().machine=='x86_64' else b'x86_64'))
    if case=='feed':
        active=original.replace(b'<title>Folio<',b'<title>Other<')
    if case=='signature':
        active=modified(re.sub(rb'edSignature="(.)',lambda m:b'edSignature="'+(b'A' if m[1]!=b'A' else b'B'),xml))
    if case=='file':
        payload=data[:1024]+bytes([data[1024]^1])+data[1025:]
    rc,out=run(case)
    print('GET',requests,flush=True)
    if case=='install':
        assert 'READY' in out and 'INSTALL' in out
        for _ in range(120):
            if (work/'installed/Folio.app/Contents/Info.plist').is_file():
                app = work/'installed/Folio.app'
                exe = app/'Contents/MacOS/Folio'
            if app.exists() and (app/'Contents/Info.plist').exists() and config(app)['CFBundleVersion']=='14': break
            time.sleep(.25)
        verify(target)
        assert run('prefs')[0]==0
        assert list((work/'installed').glob('*.app')) == [app]
        print('INSTALLED B VERIFIED', app.name,flush=True)
    else:
        assert rc in (3,4) and 'READY' not in out
        assert ('DOWNLOAD' in out) == (case in ['file','interrupted'])
        verify(reference)
        print('A unchanged',case,flush=True)
server.shutdown()
