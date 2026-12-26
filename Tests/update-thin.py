"""Private, isolated loopback test. Only disposable bundles are re-signed."""
from pathlib import Path
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from xml.etree import ElementTree as ET
from test_folio import Books
import functools, os, plistlib, subprocess as sp, tempfile, threading, time, uuid, zipfile, sys

root=Path(__file__).resolve().parents[1]
qa=root/'build/qa'
work=Path(tempfile.mkdtemp(dir=qa))
key=Path((qa/'keypath').read_text().strip())/'key'
tool=key.parent/'bin/sign_update'
sign=[tool,'--ed-key-file',key]
domain='app.folio.uitest.'+str(uuid.uuid4())
web=work/'assets'
web.mkdir()
home=work/'home'
home.mkdir()
server=ThreadingHTTPServer(('127.0.0.1',0),functools.partial(SimpleHTTPRequestHandler,directory=str(web)))
base=f'http://127.0.0.1:{server.server_port}'
threading.Thread(target=server.serve_forever,daemon=True).start()
def run(*a,**kw):
    return sp.run(a,check=True,**kw)
def verify(p):
    run('codesign','--verify','--deep','--strict','--all-architectures',p)
def bundle(n):
    directory=Path((qa/f'{n}.log').read_text().splitlines()[-1])
    folder=work/str(n)
    run('ditto','-x','-k',next(directory.glob('*.zip')),folder)
    app=folder/'Folio.app'
    verify(app)
    info=app/'Contents/Info.plist'
    d=plistlib.loads(info.read_bytes())
    assert d['CFBundleVersion']==str(n) and d['SURequireSignedFeed'] and d['SUVerifyUpdateBeforeExtraction']
    assert d['SUFeedURL'].startswith('http://127.0.0.1:')
    d.update(CFBundleIdentifier=domain,SUFeedURL=base+'/appcast.xml',SUPublicEDKey=(qa/'public').read_text().strip())
    info.write_bytes(plistlib.dumps(d))
    run('codesign','--force','--sign','-',app)
    verify(app)
    return app
reference,target=bundle(13),bundle(14)
app=work/'installed/Folio.app'
run('ditto',reference,app)
exe=app/'Contents/MacOS/Folio'
env=dict(os.environ,CFFIXED_USER_HOME=str(home))
name='Folio-1.10.0-14-universal-PRIVATE-ADHOC.zip'
def thin(arch):
    p=work/arch/'Folio.app'
    run('ditto',target,p)
    binaries=[p/'Contents/MacOS/Folio']
    fw=p/'Contents/Frameworks/Sparkle.framework'
    lib=fw/'Versions/B'
    binaries.extend([lib/'Sparkle',lib/'Autoupdate',lib/'Updater.app/Contents/MacOS/Updater'])
    binaries.extend(lib.glob('XPCServices/*.xpc/Contents/MacOS/*'))
    assert len(binaries)==6
    for f in binaries:
        run('lipo',f,'-thin',arch,'-output',work/'slice')
        os.replace(work/'slice',f)
    for code in [lib/'Autoupdate',lib/'Updater.app',*lib.glob('XPCServices/*.xpc'),fw,p]:
        run('codesign','--force','--sign','-',code)
    verify(p)
    for f in binaries:
        actual=sp.check_output(['lipo','-archs',f],text=True).strip()
        assert actual==arch
        print(f.name,actual)
    return p
def publish(p, proof):
    z=p.parent/name
    run('ditto','-c','-k','--keepParent',p,z)
    result=sp.run(['python3',root/'Release/feed.py',tool,p,name,key],cwd=p.parent,capture_output=True,text=True)
    assert result.returncode and 'Incompatible binary or plist' in result.stderr and not (p.parent/'appcast.xml').exists(), result
    print('Release gate rejected',p.parent.name)
    sig=sp.check_output(sign+['-p',z],text=True).strip()
    run(*sign,'--verify',z,sig)
    xml=p.parent/'appcast.xml'
    xml.write_text(f'''<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
<channel><title>Folio</title><sparkle:bundleIdentifier>{domain}</sparkle:bundleIdentifier>
<item><title>Folio 1.10.0 (14)</title><sparkle:version>14</sparkle:version>
<sparkle:shortVersionString>1.10.0</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>
<enclosure url="{base}/{name}" length="{z.stat().st_size}" type="application/octet-stream" sparkle:edSignature="{sig}" folioUniversal="{proof}"/>
</item></channel></rss>''')
    run(*sign,xml)
    run(*sign,'--verify',xml)
    print('VERIFIED EdDSA ZIP + feed',z)
    for f in (z,xml):
        (web/f.name).write_bytes(f.read_bytes())
def update():
    r=sp.run([exe],env=dict(env,FOLIO_UPDATE_SCENARIO='install'),capture_output=True,timeout=60)
    print(r.stderr.decode(),r.returncode,flush=True)
    return r.returncode,r.stderr
def check(ref):
    verify(app)
    run('python3',root/'Release/compare.py',ref,app)
    book=Books()
    book.setUp()
    try:
        book.html('<p>Architecture check</p>')
        run(exe,'--convert',book.i,book.o,env=env)
        with zipfile.ZipFile(book.o) as epub:
            assert epub.testzip() is None and epub.read('mimetype')==b'application/epub+zip'
    finally:
        book.doCleanups()
    print('MATCH + CONVERT OK',ref)
print(work,domain,flush=True)
run('ditto','-c','-k','--keepParent',target,target.parent/name)
run('python3',root/'Release/feed.py',tool,target,name,key,cwd=target.parent)
feed=target.parent/'appcast.xml'
proof=ET.parse(feed).find('.//enclosure').get('folioUniversal')
assert proof
check(reference)
for arch in ['arm64','x86_64']:
    publish(thin(arch),proof)
    rc,log=update()
    assert rc==4 and b'app.folio.updates Code=2' in log and b'DOWNLOAD' not in log and b'READY' not in log
    check(reference)
# Keep the signed, approved universal feed intact but serve a thin ZIP instead.
print('Swapped payload under original universal appcast')
(web/feed.name).write_bytes(feed.read_bytes())
rc,log=update()
assert rc==4 and b'DOWNLOAD' in log and b'REJECT' in log and b'READY' not in log
check(reference)
for f in [feed,target.parent/name]:
    (web/f.name).write_bytes(f.read_bytes())
try:
    rc,log=update()
    assert rc==0 and b'READY' in log and b'INSTALL' in log
    for _ in range(120):
        info=app/'Contents/Info.plist'
        if info.exists() and plistlib.loads(info.read_bytes())['CFBundleVersion']=='14':
            break
        time.sleep(.25)
    check(target)
    print('PASS signed thin ZIP rejection and universal A -> B')
finally:
    run('xcrun','swift','-e',f'import AppKit; for a in NSRunningApplication.runningApplications(withBundleIdentifier:"{domain}") {{ print(a.terminate()) }}')
