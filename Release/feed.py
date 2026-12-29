"""Prepare and verify a local feed. No publishing or network access."""
from pathlib import Path
import hashlib
import os
import plistlib
import re
import runpy
from xml.etree import ElementTree as ET
import shutil
import subprocess
import sys
import tempfile
from xml.sax.saxutils import escape

tool, app, filename = sys.argv[1:4]
archive = Path(filename)
here = Path(__file__).resolve().parent
info = plistlib.loads((Path(app)/'Contents/Info.plist').read_bytes())
version, build = info['CFBundleShortVersionString'], info['CFBundleVersion']


def valid_build(value):
    return isinstance(value, str) and re.fullmatch(r'[1-9][0-9]{0,17}', value)

if not valid_build(build):
    sys.exit('Invalid build number')
tag = f'v{version}-{build}'
name = f'Folio-{version}-{build}-universal'
identity = info['CFBundleIdentifier']
approve = ['xcrun', 'swift', here/'architecture.swift', 'sign', info['FolioArchitectureKey']]
beta = identity == 'app.folio.htmltoepub.beta'
bundle = 'Folio.app'
feed = Path('beta-adhoc-not-notarized.xml' if beta else 'appcast.xml')
public = 'FolioReleases' in info
if public:
    mode = 'beta' if beta else 'release'
    settings = runpy.run_path(str(here/'channel.py'))['channel'](mode, build)
    base = 'https://github.com/'+settings['Repository']+'/releases'
    dmg = Path(name+'.dmg')
    if beta:
        tag = 'beta-'+tag
        name += '-BETA-ADHOC-NOT-NOTARIZED'
        approve[3] = 'sign-beta'
        if any(info.get(k) != 'Folio' for k in ('CFBundleDisplayName', 'CFBundleName')):
            sys.exit('Invalid beta application name')
        if info.get('FolioDistribution') != 'BETA – AD HOC / NOT NOTARIZED' or info.get('FolioNotarized') is not False:
            sys.exit('Missing beta label')
    elif identity != 'app.folio.htmltoepub' or 'FolioDistribution' in info:
        sys.exit('Invalid production identity')
    if (any(info.get(k) is not True for k in ('SURequireSignedFeed','SURequireFeedBundleIdentifier','SUVerifyUpdateBeforeExtraction'))
            or any(info.get(k) is not False for k in ('SUAllowsKeyRotationBeforeExtraction','SUAllowsPackageUpdates'))
            or info.get('SUSignedFeedFailureExpirationInterval') != 0):
        sys.exit('Unsafe Sparkle configuration')
    if (sys.argv[4:] != [mode] or filename != name+'.zip' or not dmg.is_file()
            or Path(app).name != bundle or info['FolioReleases'] != base
            or info['SUFeedURL'] != base+'/latest/download/'+feed.name
            or info['SUPublicEDKey'] != settings['PublicKey']
            or info['FolioArchitectureKey'] != settings['ArchitectureKey']):
        sys.exit('Incomplete or inconsistent release')
    signer = [tool, '--account', 'folio-beta' if beta else 'folio-production']
    base += '/download/' + tag
else:
    base = info['SUFeedURL'].rsplit('/',1)[0]
    if beta or not base.startswith('http://127.0.0.1:') or filename != name+'-PRIVATE-ADHOC.zip' or len(sys.argv) != 5:
        sys.exit('Expected private staging')
    signer = [tool, '--ed-key-file', sys.argv[4]]
    approve.append(Path(sys.argv[4]).with_name('arch'))

def digest(path):
    if path.is_symlink() or not path.is_file():
        sys.exit('Expected regular file')
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024*1024), b''):
            result.update(chunk)
    return result.digest()

def check_archives():
    if digest(snapshot) != checked or digest(archive) != checked:
        sys.exit('ZIP changed during release')

# Check and sign the very same private snapshot. Never infer slices from the
# filename, the build directory or the feed. Recheck the outgoing file below.
url = base+'/'+filename
title = 'Folio'
with tempfile.TemporaryDirectory(dir=Path.cwd()) as temp:
    snapshot = Path(temp)/filename
    checked = digest(archive)
    shutil.copyfile(archive, snapshot)
    snapshot.chmod(0o400)
    check_archives()
    folder = Path(temp)/'unpacked'
    subprocess.run(['ditto','-x','-k',snapshot,folder],check=True)
    packed = folder/bundle
    subprocess.run(['codesign','--verify','--deep','--strict','--all-architectures',packed],check=True)
    subprocess.run(['bash','-ec','source "$1"; check_slices "$2"','audit',here/'sparkle.sh',packed],check=True)
    subprocess.run([sys.executable,here/'compare.py',app,packed],check=True)
    check_archives()
    if public:
        if not beta:
            subprocess.run(['codesign','--verify','--strict','--check-notarization',packed],check=True)
        actual = subprocess.check_output([Path(tool).with_name('generate_keys'),*signer[1:],'-p'],text=True).strip()
        if actual != info['SUPublicEDKey']:
            sys.exit('Wrong signing identity')
    signature = subprocess.check_output(signer+['-p',snapshot],text=True).strip()
    check_archives()
    subprocess.run(signer+['--verify',snapshot,signature],check=True)
    check_archives()
    message = f'Folio universal v1\n{identity}\n{build}\n{version}\n{url}\n{signature}\n'
    proof = subprocess.check_output(approve,input=message,text=True).strip()
    check_archives()
    length = snapshot.stat().st_size
    subprocess.run(signer+['--verify',archive,signature],check=True)
    check_archives()
    pending = Path(temp)/feed.name
    original = f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel>
<title>{title}</title>
<sparkle:bundleIdentifier>{escape(identity)}</sparkle:bundleIdentifier>
<item>
<title>{title} {version} ({build})</title>
<sparkle:version>{build}</sparkle:version>
<sparkle:shortVersionString>{version}</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>{info['LSMinimumSystemVersion']}</sparkle:minimumSystemVersion>
<enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}" folioUniversal="{proof}" />
</item>
</channel>
</rss>
'''.encode('utf-8')
    pending.write_bytes(original)
    if pending.read_bytes() != original:
        sys.exit('Appcast changed before signing')
    check_archives()
    subprocess.run(signer+[pending],check=True)
    # Sparkle rewrites the declaration, namespace order and empty tags, and
    # adds signature comments. Compare the entire RSS tree including attributes.
    signed = pending.read_bytes()
    if b'<!DOCTYPE' in signed or ET.tostring(ET.fromstring(signed)) != ET.tostring(ET.fromstring(original)):
        sys.exit('Signed appcast differs from generated data')
    subprocess.run(signer+['--verify',pending],check=True)
    check_archives()
    if pending.is_symlink() or pending.read_bytes() != signed:
        sys.exit('Appcast changed during verification')
    # Atomic no-clobber publication only after both verifications.
    os.link(pending,feed)
    try:
        check_archives()
        if feed.read_bytes() != signed:
            sys.exit('Final appcast changed')
    except BaseException:
        feed.unlink()
        raise
