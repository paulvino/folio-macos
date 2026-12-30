#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CFFIXED_USER_HOME="$(mktemp -d "$PWD/build/ui-home.XXXXXX")"
export PYTHONDONTWRITEBYTECODE=1
mkdir -p build/screens
python3 -c 'import sys; sys.path.insert(0,"Tests"); from test_gallery import png; open("build/synthetic.png","wb").write(png(480,720))'
python3 - <<'PY'
import sys, shutil
sys.path.insert(0, "Tests")
from test_folio import Books
b = Books()
b.setUp()
b.html('<p>Synthetic text<img alt="Sample"></p>')
from pathlib import Path
Path('build/synthetic.html').write_text(b.i.read_text().replace('lang="en"','lang="fr-CA"'))
from test_budget import make, noise
from pathlib import Path
# A new cover overflows this input until duplicate assets are merged.
image = noise(47, 800, 800)
make(Path('build/limit.epub'), {'inline.png':image, 'duplicate.png':image},
     size=23999999, title='Synthetic title')
b.doCleanups()
PY
python3 Tests/ui_fixture.py 'build/The Blue Atlas.epub'
# Exactly at the shipping limit, ordinary paragraph styling would make this
# book too large. No cover/metadata edits, no images or dedup candidates.
python3 - <<'PYFIX'
import sys
sys.path.insert(0,"Tests")
from pathlib import Path
from test_budget import make
from test_audit28_epub_budget import files,pack
src=Path("build/audit28-layout-budget.epub")
make(src,{})
data=files(src)
data["text.xhtml"]=data["text.xhtml"].replace(b"</body>",b"<p>First line.</p><p>Second line.</p></body>")
pack(src,data,exact=24000000)
PYFIX
app="$CFFIXED_USER_HOME/Folio.app"
ditto dist/Folio.app "$app"
cp build/UITest "$app/Contents/MacOS/Folio"
plutil -replace CFBundleIdentifier -string "app.folio.uitest.$(uuidgen)" "$app/Contents/Info.plist"
for lang in en ru; do
  # Only the isolated test bundle can point at the in-process relay.
  python3 - "$app/Contents/Resources/Feedback.plist" "$lang" <<'PY'
import plistlib,sys
config = dict(Enabled=False)
if sys.argv[2] == "ru":
    config = dict(Enabled=True, Repository="test/folio", RelayURL="https://relay.invalid/v1/issues",
                  BugURL="https://github.com/test/folio/issues/new?template=bug.yml",
                  FeatureURL="https://github.com/test/folio/issues/new?template=feature.yml")
with open(sys.argv[1],"wb") as stream:
    plistlib.dump(config,stream)
PY
  codesign --force --sign - "$app"
  EXPECTED_UI="$lang" "$app/Contents/MacOS/Folio" -AppleLanguages '(ru)' -AppleLocale ru_RU
done

python3 - <<'PY'
import zipfile, xml.etree.ElementTree as ET
for interface, book in [('en','fr-CA'), ('ru','fr-CA')]:
    with zipfile.ZipFile(f'build/{interface}.epub') as z:
        opf = ET.fromstring(z.read('EPUB/content.opf'))
        assert opf.findtext('.//{http://purl.org/dc/elements/1.1/}language') == book
        assert opf.findtext('.//{http://purl.org/dc/elements/1.1/}title') == 'Synthetic title'
        nav = ET.fromstring(z.read('EPUB/nav.xhtml'))
        assert nav.findtext('.//{*}h1') == 'Contents' and nav.findtext('.//{*}h2') == 'Pages'
for lang in ('en','ru'):
    with zipfile.ZipFile(f'build/redesign-edited-{lang}.epub') as z:
        assert not z.testzip()
        op=ET.fromstring(z.read('book.opf')); dc='{http://purl.org/dc/elements/1.1/}'
        md=op.find('{*}metadata')
        assert [x.text for x in md.findall(dc+'title')]==['Atlas alternatif','A & B <3']
        assert [x.text for x in md.findall(dc+'creator')]==['A. Second','J & M']
        assert md.findtext(dc+'publisher')=='Wave House' and md.findtext(dc+'language')=='fr-CA'
        assert md.findtext(dc+'description')=='Safe original test.'
        assert {n.get('refines') for n in md.findall('{*}meta') if n.get('refines')}=={'#author-main','#title-main','#title-alt','#second'}
        assert op.find('.//{*}item[@properties="cover-image"]') is not None
print('Editable EPUB metadata: primary title and author, literal &, refinements, second author, language and original cover OK')
print('EPUB metadata after switches: source fr-CA retained under both interfaces OK')
PY
