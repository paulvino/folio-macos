"""Offline feed integrity tests with the cached SDK and disposable private keys."""
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree as ET
import hashlib, os, plistlib, re, runpy, subprocess as sp, sys, tempfile

root = Path(__file__).resolve().parents[1]
script = root/'Release/feed.py'
run = sp.run

def output(*args):
    return sp.check_output(args,text=True).strip()

def exercise(fault, build='16'):
    info['CFBundleVersion'] = build
    plist.write_bytes(plistlib.dumps(info))
    name = f'Folio-1.10.0-{build}-universal-PRIVATE-ADHOC.zip'
    archive = Path(name)
    feed = Path('appcast.xml')
    archive.write_bytes(b'fixture')
    injected = []
    calls = []

    def step(argv, **kwargs):
        # Mock bundle checks for a synthetic payload. Exercise the real
        # Sparkle signer, its verifier and the private Swift approval path.
        calls.append(str(argv[0]))
        if argv[0] == 'ditto':
            snapshot = argv[3]
            assert snapshot.read_bytes() == b'fixture'
            if fault == 'after-extraction':
                snapshot.unlink()
                snapshot.write_bytes(b'other')
                injected.append(fault)
            return sp.CompletedProcess(argv,0)
        if argv[0] in ('codesign','bash',sys.executable):
            return sp.CompletedProcess(argv,0)
        if argv[0] == tool and '-p' in argv and fault == 'at-sign':
            argv[-1].unlink()
            argv[-1].write_bytes(b'other')
            injected.append(fault)
        if argv[0] == 'xcrun':
            assert argv[-1] == work/'arch' and argv[3] == 'sign'
        else:
            assert argv[:3] == signer
        xml = argv[-1] if isinstance(argv[-1],Path) and argv[-1].suffix=='.xml' else None
        if xml and '--verify' not in argv and fault == 'resigned-xml':
            xml.write_bytes(xml.read_bytes().replace(b'folioUniversal="',b'folioUniversal="X'))
            injected.append(fault)
        result = run(argv,**kwargs)
        if xml and '--verify' in argv:
            if fault == 'late-zip':
                archive.write_bytes(b'other')
                injected.append(fault)
            if fault == 'late-xml':
                xml.write_bytes(xml.read_bytes()+b' ')
                injected.append(fault)
        if '--verify' in argv and argv[-2] == archive and fault == 'outgoing':
            archive.write_bytes(b'other')
            injected.append(fault)
        return result

    with patch.object(sys,'argv',[str(script),tool,app,name,work/'ed']), patch.object(sp,'run',step):
        try:
            runpy.run_path(str(script),run_name='__main__')
        except SystemExit as error:
            assert error.code and fault and not feed.exists()
            if fault=='invalid':
                assert not calls and error.code=='Invalid build number'
            else:
                assert injected==[fault] and ('changed' in error.code or 'differs' in error.code)
            print('Blocked',fault,build,error.code)
        else:
            assert not fault
            run(signer+['--verify',feed],check=True)
            enclosure = ET.parse(feed).find('./channel/item/enclosure')
            sig = enclosure.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature']
            run(signer+['--verify',archive,sig],check=True)
            assert int(enclosure.attrib['length'])==archive.stat().st_size
            proof = enclosure.attrib['folioUniversal']
            data = (f"Folio universal v1\n{info['CFBundleIdentifier']}\n{build}\n1.10.0\n"
                    f"{enclosure.attrib['url']}\n{sig}\n")
            run(['xcrun','swift','-e','''
import Foundation
import CryptoKit
let key = try P256.Signing.PublicKey(x963Representation: Data(base64Encoded: CommandLine.arguments[1])!)
let proof = try P256.Signing.ECDSASignature(derRepresentation: Data(base64Encoded: CommandLine.arguments[2])!)
let bytes = FileHandle.standardInput.readDataToEndOfFile()
guard key.isValidSignature(proof, for: bytes) else { exit(1) }
''',arch,proof],text=True,input=data,check=True)
            print('Signed feed and ZIP verified',build)
            feed.unlink()

with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    os.chdir(work)
    sdk = root/'build/sparkle/sdk.tar.xz'
    pin = re.search(r'local pin=([a-f0-9]+)',(root/'Release/sparkle.sh').read_text())[1]
    assert hashlib.sha256(sdk.read_bytes()).hexdigest()==pin
    run(['tar','-xf',sdk,'bin/sign_update'],check=True)
    tool = work/'bin/sign_update'
    signer = [tool,'--ed-key-file',work/'ed']
    public = output('xcrun','swift',root/'Tests/update-key.swift',work/'ed')
    arch = output('xcrun','swift',root/'Release/architecture.swift','test-key',work/'arch')
    app = work/'Folio.app'
    plist = app/'Contents/Info.plist'
    plist.parent.mkdir(parents=True)
    info = dict(CFBundleShortVersionString='1.10.0',CFBundleIdentifier='app.folio.uitest',
                FolioArchitectureKey=arch,SUPublicEDKey=public,LSMinimumSystemVersion='12.0',
                SUFeedURL='http://127.0.0.1:48763/appcast.xml')
    # Isolate the production floor from the checkout. Stop before any external tool.
    local = work/'Release/feed.py'
    local.parent.mkdir()
    local.write_bytes(script.read_bytes())
    (local.parent/'channel.py').write_bytes((script.parent/'channel.py').read_bytes())
    (work/'Release.plist').write_bytes(plistlib.dumps({'Updates':{'HighestBuild':15},'Beta':{}}))
    for candidate in ('14','15'):
        plist.write_bytes(plistlib.dumps(dict(info,FolioReleases='fixture',CFBundleVersion=candidate)))
        with patch.object(sys,'argv',[str(local),tool,app,'unused']), patch.object(sp,'run') as forbidden:
            try:
                runpy.run_path(str(local),run_name='__main__')
            except SystemExit as error:
                assert error.code=='Expected a newer build'
            else:
                raise AssertionError(candidate)
            forbidden.assert_not_called()
        print('Blocked stale production feed',candidate)
    for bad in ['0','016','1000000000000000000','18446744073709551632']:
        exercise('invalid',bad)
    for fault in ['after-extraction','at-sign','outgoing','resigned-xml','late-zip','late-xml']:
        exercise(fault)
    exercise(None)
    exercise(None,'999999999999999999')
