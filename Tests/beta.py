"""Offline beta packaging test. Only disposable keys, no Keychain or Apple calls."""
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree as ET
import hashlib, os, plistlib, re, runpy, shutil, subprocess as sp, sys, tempfile

root = Path(__file__).resolve().parents[1]
preview = Path(sys.argv[1]).resolve()
run = sp.run
def output(*args):
    return sp.check_output(args, text=True).strip()

with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    os.chdir(work)
    run(['shasum','-a','256','-c','SHA256SUMS'],cwd=preview,check=True)
    run(['ditto','-x','-k',next(preview.glob('*.zip')),work],check=True)
    app = work/'Folio.app'
    plist = app/'Contents/Info.plist'
    info = plistlib.loads(plist.read_bytes())
    assert info['CFBundleName'] == info['CFBundleDisplayName'] == 'Folio'
    assert info['CFBundleIdentifier']=='app.folio.htmltoepub.beta.preview'
    assert info['FolioNotarized'] is False and 'PRIVATE' in info['FolioDistribution']
    assert not {'SUPublicEDKey','SUFeedURL','FolioReleases','FolioArchitectureKey'} & info.keys()
    for path in app.rglob('*'):
        if path.is_symlink(): continue
        assert not path.stat().st_mode & 0o022, path
        if path.is_file():
            assert path.suffix.lower() not in ('.p8','.key','.pem','.p12','.pkg','.mobileprovision')
            assert not re.search(b'-----BEGIN [^-]*PRIVATE KEY',path.read_bytes())
    run(['codesign','--verify','--strict','--deep','--all-architectures',app],check=True)
    print('Preview permissions, metadata, signature and secret markers OK')
    for folder in ('Release','Resources'):
        shutil.copytree(root/folder,work/folder)
    shutil.copy(root/'README.md',work)
    shutil.copy(root/'README.ru.md',work)
    guide = (app/'Contents/Resources/Руководство.txt').read_text()
    assert '## Getting started' in guide and '## Как пользоваться' in guide
    assert '## Feedback' in guide and '## Обратная связь' in guide
    assert '/releases/download/' not in guide
    script = work/'Release/feed.py'
    sdk = root/'build/sparkle/sdk.tar.xz'
    pin = re.search(r'local pin=([a-f0-9]+)',Path('Release/sparkle.sh').read_text())[1]
    assert hashlib.sha256(sdk.read_bytes()).hexdigest()==pin
    run(['tar','-xf',sdk,'bin/sign_update'],check=True)
    tool = work/'bin/sign_update'
    public = output('xcrun','swift',root/'Tests/update-key.swift',work/'ed')
    arch = output('xcrun','swift','Release/architecture.swift','test-key',work/'arch')
    config = plistlib.loads((root/'Release.plist').read_bytes())
    beta = config['Beta']
    beta.update(Repository='example/fixture',PublicKey=public,ArchitectureKey=arch,
                QAApproved=True,RightsApproved=True)
    build, version = info['CFBundleVersion'],info['CFBundleShortVersionString']
    name = f'Folio-{version}-{build}-universal'
    for ext in ('zip','dmg'):
        assert (preview/(name+'-PRIVATE.'+ext)).is_file()
    def save():
        Path('Release.plist').write_bytes(plistlib.dumps(config))
    def blocked():
        save()
        assert run([sys.executable,'Release/channel.py','beta',build]).returncode
    for field in ('QAApproved','RightsApproved','Repository','PublicKey','ArchitectureKey'):
        value = beta[field]
        beta[field] = False if value is True else ''
        blocked()
        beta[field] = value
    for field in ('Repository','PublicKey','ArchitectureKey'):
        old = config['Updates'][field]
        config['Updates'][field] = beta[field]
        blocked()
        config['Updates'][field] = old
    save()
    assert run([sys.executable,'Release/channel.py','beta',str(config['Updates']['HighestBuild'])]).returncode
    shutil.copy('Resources/Info.plist',plist)
    run([sys.executable,'Release/beta.py','beta',app,name],check=True)
    # Stub only the Keychain lookups in configure_updates.
    Path('bin/generate_keys').write_text('''#!/bin/bash
[[ $* == "--account folio-beta -p" && $FAULT != missing-ed ]] || exit 1
if [[ $FAULT == wrong-ed ]]; then echo wrong; else echo "$ED"; fi
''')
    Path('bin/generate_keys').chmod(0o700)
    for fault in ('missing-ed','wrong-ed','missing-arch','wrong-arch','none'):
        before = plist.read_bytes()
        result = run(['bash','-ec','''
source Release/sign.sh
source Release/sparkle.sh
SDKROOT_SPARKLE=$PWD
ROOT=$PWD
MODE=beta
xcrun() {
  [[ $1 == swift && $2 == "$ROOT/Release/architecture.swift" && $3 == check-beta && $4 == "$ARCH" && $FAULT != missing-arch && $FAULT != wrong-arch ]]
}
configure_updates'''],env=dict(os.environ,FAULT=fault,ED=public,ARCH=arch,APP=str(app),BUILD=build))
        if fault=='none': assert result.returncode==0
        else:
            assert result.returncode
            plist.write_bytes(before)
    info = plistlib.loads(plist.read_bytes())
    assert info['CFBundleName'] == info['CFBundleDisplayName'] == 'Folio'
    assert info['CFBundleIdentifier']=='app.folio.htmltoepub.beta'
    assert info['SUPublicEDKey']==public and info['FolioArchitectureKey']==arch
    assert info['SURequireSignedFeed'] and info['SUVerifyUpdateBeforeExtraction']
    assert info['SURequireFeedBundleIdentifier'] and not info['SUAllowsPackageUpdates']
    assert not info['SUAllowsKeyRotationBeforeExtraction'] and info['SUSignedFeedFailureExpirationInterval']==0
    run(['codesign','--force','--sign','-',app],check=True)
    archive = Path(name+'-BETA-ADHOC-NOT-NOTARIZED.zip')
    run(['ditto','-c','-k','--keepParent',app,archive],check=True)
    Path(name+'.dmg').touch()  # presence only, DMG checked by build.sh
    feed = Path('beta-adhoc-not-notarized.xml')
    signer = [tool,'--ed-key-file',work/'ed']
    def temporary_keys(argv,**kwargs):
        if argv[0]==tool:
            assert argv[1:3]==['--account','folio-beta']
            argv = signer+argv[3:]
        elif argv[0]=='xcrun':
            assert argv[3:]==['sign-beta',arch]
            argv = argv[:3]+['sign',arch,work/'arch']
        return run(argv,**kwargs)
    with patch.dict(os.environ,ED=public,FAULT='none'), patch.object(sp,'run',temporary_keys):
        for mode in ('release','beta'):
            with patch.object(sys,'argv',[str(script),tool,app,archive.name,mode]):
                try:
                    runpy.run_path(str(script),run_name='__main__')
                except SystemExit as error:
                    assert mode=='release' and error.code=='Incomplete or inconsistent release'
                else:
                    assert mode=='beta'
    run(signer+['--verify',feed],check=True)
    channel = ET.parse(feed).find('channel')
    assert channel.findtext('title') == 'Folio'
    assert channel.findtext('item/title') == f'Folio {version} ({build})'
    install = (app/'Contents/Resources/INSTALL.md').read_text()
    assert name+'.dmg' in install and 'Folio.app' in install and 'drag Folio Beta.app' not in install and 'перетащите Folio Beta.app' not in install
    assert 'notarized this build' in install and 'не нотариализована' in install
    assert 'Gatekeeper' in install and '@STATUS@' not in install
    item = channel.find('item/enclosure')
    sig = item.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature']
    run(signer+['--verify',archive,sig],check=True)
    assert item.attrib['url']==f'https://github.com/example/fixture/releases/download/beta-v{version}-{build}/{archive}'
    assert item.attrib['folioUniversal'] and not Path('appcast.xml').exists()
    for path in app.rglob('*'):
        if path.is_file():
            assert all((work/key).read_bytes() not in path.read_bytes() for key in ('ed','arch'))
    print('Beta gates, isolated identity, actual universal ZIP and signed beta XML OK')
