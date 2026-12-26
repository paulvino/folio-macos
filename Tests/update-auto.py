"""Additional opt-in rehearsal. Both disposable copies get one unique preference domain."""
import os, plistlib, subprocess as sp, tempfile, time, threading, uuid
from pathlib import Path
from http.server import SimpleHTTPRequestHandler,ThreadingHTTPServer
import functools
root = Path(__file__).resolve().parents[1]
qa = root/'build/qa'
work = Path(tempfile.mkdtemp(dir=qa))
key = Path((qa/'keypath').read_text().strip())/'key'
sign = [key.parent/'bin/sign_update','--ed-key-file',key]
domain='app.folio.uitest.'+str(uuid.uuid4())
web=work/'assets'
web.mkdir()
apps=[]
for n in (13,14):
    d=Path((qa/f'{n}.log').read_text().splitlines()[-1])
    source=next(d.glob('*.zip'))
    dest=work/str(n)
    sp.run(['ditto','-x','-k',source,dest],check=True)
    app=dest/'Folio.app'
    apps.append(app)
    sp.run(['plutil','-replace','CFBundleIdentifier','-string',domain,app/'Contents/Info.plist'],check=True)
    sp.run(['codesign','--force','--sign','-',app],check=True)
archive=web/source.name
sp.run(['ditto','-c','-k','--keepParent',apps[1],archive],check=True)
sp.run(['python3',root/'Release/feed.py',sign[0],apps[1],archive.name,key],cwd=web,check=True)
downloaded=threading.Event()
class Handler(SimpleHTTPRequestHandler):
    def do_GET(self):
        super().do_GET()
        if self.path=='/'+archive.name:
            downloaded.set()
server=ThreadingHTTPServer(('127.0.0.1',48763),functools.partial(Handler,directory=str(web)))
threading.Thread(target=server.serve_forever,daemon=True).start()
def build():
    return plistlib.loads((apps[0]/'Contents/Info.plist').read_bytes())['CFBundleVersion']
print(work,domain,flush=True)
home=work/'home'
home.mkdir()
proc=sp.Popen([apps[0]/'Contents/MacOS/Folio','-SUEnableAutomaticChecks','YES','-SUAutomaticallyUpdate','YES'],
              env=dict(os.environ,CFFIXED_USER_HOME=str(home)))
try:
    assert downloaded.wait(35), 'No automatic download'
    time.sleep(8)
    assert proc.poll() is None and build()=='13'
    print('Auto download finished, A still running',flush=True)
finally:
    if proc.poll() is None:
        sp.run(['xcrun','swift','-e',f'import AppKit; if let a = NSRunningApplication(processIdentifier: {proc.pid}), a.bundleIdentifier == "{domain}" {{ print(a.terminate()) }}'],check=True)
        proc.wait(timeout=20)
for _ in range(100):
    if (apps[0]/'Contents/Info.plist').exists() and build()=='14': break
    time.sleep(.25)
sp.run(['codesign','--verify','--deep','--strict',apps[0]],check=True)
sp.run(['python3',root/'Release/compare.py',apps[0],apps[1]],check=True)
print('B installed on normal quit',flush=True)
