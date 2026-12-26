"""Offline EN/RU resource and packaged release checks."""
from pathlib import Path
import json
import plistlib
import re

root = Path(__file__).resolve().parents[1]
bundle = root / 'dist/Folio.app/Contents'
resources = root / 'Resources'
source = '\n'.join(path.read_text() for path in (root / 'Sources').glob('*.[mh]'))


def catalog(language):
    path = Path(language + '.lproj/Localizable.strings')
    data = (resources / path).read_bytes()
    assert data == (bundle / 'Resources' / path).read_bytes(), path
    entries = {}
    for line in data.decode().splitlines():
        key, value = map(json.loads, line.removesuffix(';').split(' = ', 1))
        assert key not in entries and value.strip(), key
        entries[key] = value
    return entries


en, ru = catalog('en'), catalog('ru')
assert en.keys() == ru.keys()
assert en['ui.russian'] == ru['ui.russian'] == 'Русский'
assert en['ui.english'] == ru['ui.english'] == 'English'
for key in en:
    assert '@"' + key + '"' in source, key
    assert re.findall(r'%l?[u@ds%]', en[key]) == re.findall(r'%l?[u@ds%]', ru[key]), key
    assert key == 'ui.russian' or not re.search('[А-Яа-яЁё]', en[key]), key
for name in ('AppController.m', 'CoverGallery.m', 'BookEngine.m', 'Diagnostics.m'):
    assert not re.search('[А-Яа-яЁё]', (root / 'Sources' / name).read_text()), name
for key in re.findall(r'FolioString\(@"([^"]+)"', source):
    assert key in en, key
for key in re.findall(r'@"((?:drive|download|stage|status)\.\w+)"', source):
    assert key in en, key
assert 'AppleLanguages"' not in source
info = plistlib.loads((bundle / 'Info.plist').read_bytes())
assert info == plistlib.loads((resources / 'Info.plist').read_bytes())
assert info['UIDesignRequiresCompatibility'] and info['CFBundleDevelopmentRegion'] == 'en'
release = plistlib.loads((root / 'Release.plist').read_bytes())
feedback = plistlib.loads((bundle / 'Resources/Feedback.plist').read_bytes())
assert feedback == {k: release['Feedback'][k] for k in ('Repository','BugURL','FeatureURL','RelayURL','Enabled')}
assert not any(release['Donations'].values())
about = plistlib.loads((bundle / 'Resources/About.plist').read_bytes())
assert about == {k: release[k] for k in ('Links', 'PublicAuthor')}
assert not (bundle / 'Resources/Release.plist').exists()
assert not re.search(r'donat|sponsor|funding', source + (root/'README.md').read_text(), re.I)
assert not (root/'.github/FUNDING.yml').exists()
print(f"EN/RU: {len(en)} keys, format arguments, About, disabled support, bundle "
      f"{info['CFBundleShortVersionString']} ({info['CFBundleVersion']}) OK")
