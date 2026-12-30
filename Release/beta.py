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
info.update(CFBundleIdentifier=identity, CFBundleDisplayName='Folio', CFBundleName='Folio',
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

HTML → EPUB · Reflowable EPUB 2/3 · EN/RU
Universal arm64 / x86_64 · macOS 12.0 or later

- A cleaner, lighter interface: a larger drop area, automatic title and author, optional cover and settings grouped under Advanced.
- Folio now keeps first-line indents and compact spacing around page-navigation markers in ordinary prose, in both HTML conversion and EPUB optimization. Intentional scene breaks, headings and verse keep their own layout.
- The suggested output filename keeps the original base name. Save to a different folder to keep both EPUBs under the same name.

Apple has not verified the developer. {en} The export limit is 24,000,000 bytes including the cover. Read INSTALL.md before opening the DMG.

- Обновлённый, более лёгкий интерфейс: увеличенная область выбора книги, автоматически определяемые название и автор, необязательная обложка, дополнительные настройки в отдельном блоке.
- Folio теперь сохраняет красные строки и плотные интервалы вокруг навигационных отметок страниц в обычной прозе как при преобразовании HTML, так и при оптимизации EPUB. Намеренные разделители сцен, заголовки и стихи сохраняют своё оформление.
- Для результата предлагается исходное имя файла. Чтобы сохранить обе книги EPUB под одним именем, выберите другую папку.

Apple не проверила разработчика. {ru} Лимит экспорта с обложкой – 24 000 000 байт. Перед открытием DMG прочитайте INSTALL.md.
"""
(resources/'NOTES.md').write_text(notes)
credits = resources/'Acknowledgments.txt'
credits.write_text(header+'\n'+'\n'.join(credits.read_text().splitlines()[1:])+'\n')
# Include usage and feedback only. The installation links in the public
# README point to the previous release until the new assets are verified.
guide = [install]
for path, heading, credit in [('README.md', '## Getting started', 'Created by **'),
                              ('README.ru.md', '## Как пользоваться', 'Автор: **')]:
    text = Path(path).read_text()
    guide.append(text[text.index(heading):text.rindex(credit)].strip())
(resources/'Руководство.txt').write_text('\n\n'.join(guide)+'\n')
