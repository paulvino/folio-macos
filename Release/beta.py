"""Generate only beta metadata and user-facing files before signing."""
from pathlib import Path
import plistlib
import sys

mode, app, name = sys.argv[1:]
if mode not in ('beta', 'beta-preview'):
    sys.exit('Expected beta profile')
private = mode == 'beta-preview'
resources = Path(app)/'Contents/Resources'
plist = resources.parent/'Info.plist'
info = plistlib.loads(plist.read_bytes())
config = plistlib.loads(Path('Release.plist').read_bytes())
build, version = info['CFBundleVersion'], info['CFBundleShortVersionString']
if (any(k in info for k in ('SUFeedURL','SUPublicEDKey','FolioArchitectureKey','FolioReleases'))
        or config['Links'] or any(config['Feedback'].values()) or any(config['Donations'].values())):
    sys.exit('Unexpected channel or external integration')
status = ('PRIVATE ' if private else '') + 'BETA – AD HOC / NOT NOTARIZED'
identity = 'app.folio.htmltoepub.beta' + ('.preview' if private else '')
info.update(CFBundleIdentifier=identity, CFBundleDisplayName='Folio Beta', CFBundleName='Folio Beta',
            FolioDistribution=status, FolioNotarized=False)
plist.write_bytes(plistlib.dumps(info))
install = Path('Release/BETA-INSTALL.md').read_text()
if private:
    en, ru = 'Updates disabled.', 'Обновления отключены.'
else:
    en, ru = 'Sparkle checks the beta channel only.', 'Sparkle проверяет только канал beta.'
    page = 'https://github.com/'+config['Beta']['Repository']+'/releases/tag/beta-v'+version+'-'+build
    install = install.replace('No official URL has been confirmed yet.',page).replace('Официальный адрес пока не подтвержден.',page)
for key, value in dict(VERSION=version,BUILD=build,STATUS=status,NAME=name,UPDATE_EN=en,UPDATE_RU=ru).items():
    install = install.replace('@'+key+'@', value)
(resources/'INSTALL.md').write_text(install)
header = install.splitlines()[0]
notes = f"""{header}

AO3 HTML → EPUB 3 · Reflowable EPUB 2/3 · EN/RU
Universal arm64 / x86_64 · macOS 12.0 deployment target

Apple has not verified the developer. {en} The export limit is 24,000,000 bytes including the cover.
Physical Intel and macOS 12.0 unverified. Read INSTALL.md before opening the DMG.

Apple не проверила разработчика. {ru} Лимит экспорта с обложкой – 24 000 000 байт.
Физический Intel и macOS 12.0 не проверены. Перед открытием DMG прочитайте INSTALL.md.
"""
(resources/'NOTES.md').write_text(notes)
credits = resources/'Acknowledgments.txt'
credits.write_text(header+'\n'+'\n'.join(credits.read_text().splitlines()[1:])+'\n')
guide = Path('README.md').read_text()
guide = '## English\n\n'+guide[guide.index('### Create a book'):guide.index('Распространение\n---')]
guide = guide[:guide.index(' Кандидат ')]+'\n\n'+guide[guide.index('При первом запуске интерфейс'):]
(resources/'Руководство.txt').write_text(install+'\n'+guide.replace('Folio.app/Contents','Folio Beta.app/Contents'))
