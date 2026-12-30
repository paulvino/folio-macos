"""Generate staging/release documents from the actual configured bundle metadata.

Run before signing, so the signed app, the disk image and the outside archive
documents carry the same edition. Never use these templates for beta artifacts.
"""
import plistlib
import re
from pathlib import Path
import sys
from urllib.parse import urlparse

def generate(mode, app, name):
    if mode not in ('staging', 'release'):
        raise ValueError('Expected non-beta staging or release profile')
    resources=Path(app)/'Contents/Resources'
    info=plistlib.loads((resources.parent/'Info.plist').read_bytes())
    version=str(info['CFBundleShortVersionString'])
    build=str(info['CFBundleVersion'])
    minimum=str(info['LSMinimumSystemVersion'])
    if not (re.fullmatch(r'\d+\.\d+\.\d+',version) and
            re.fullmatch(r'[1-9]\d{0,17}',build) and re.fullmatch(r'\d+\.\d+(?:\.\d+)?',minimum)):
        raise ValueError('Invalid bundle version, build or deployment target')
    private=mode=='staging'
    expected=f'Folio-{version}-{build}-universal'+('-PRIVATE-ADHOC' if private else '')
    if name!=expected:
        raise ValueError('Artifact name differs from bundle metadata')
    feed=info.get('SUFeedURL')
    if private:
        if feed:
            url=urlparse(feed)
            if (url.scheme!='http' or url.hostname!='127.0.0.1' or not url.port or
                    url.path!='/appcast.xml' or url.username or url.password or url.query or url.fragment):
                raise ValueError('Private QA updates must use a loopback feed')
            update_en='Updates use the local QA feed only. Do not distribute this test build.'
            update_ru='Обновления только через локальный тестовый канал. Не распространяйте сборку.'
        else:
            update_en='Sparkle updates are disabled in PRIVATE. Do not distribute this build.'
            update_ru='Обновления Sparkle отключены в PRIVATE. Не распространяйте сборку.'
        values=dict(PROFILE_EN='PRIVATE AD HOC', PROFILE_RU='частная проверка',
            SIGN_EN='Ad hoc signature. Apple has not notarized this build. The DMG is unsigned. Gatekeeper may block launch.',
            SIGN_RU='Подпись ad hoc. Нотариализации Apple нет, DMG не подписан. Возможна блокировка Gatekeeper.')
    else:
        if not feed or re.fullmatch(r'https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/releases/latest/download/appcast\.xml',feed) is None:
            raise ValueError('Release documents require a configured production update channel')
        update_en='Sparkle checks the signed production update channel.'
        update_ru='Sparkle проверяет подписанный рабочий канал обновлений.'
        # The release workflow will sign, notarize and verify before these
        # documents can appear in the final promoted output.
        values=dict(PROFILE_EN='Developer ID release', PROFILE_RU='публичный выпуск',
            SIGN_EN='Release requires the verified Developer ID signature and Apple notarization of both app and DMG.',
            SIGN_RU='Для выпуска обязательны проверенная подпись Developer ID и нотариализация Apple приложения и DMG.')
    values.update(VERSION=version,BUILD=build,NAME=name,MIN_OS=minimum,UPDATE_EN=update_en,UPDATE_RU=update_ru)
    for filename in ('INSTALL.md','NOTES.md'):
        text=Path(__file__).with_name(filename).read_text()
        text=re.sub(r'@([A-Z_]+)@',lambda m: values[m.group(1)],text)
        if re.search(r'@[A-Z_]+@',text):raise ValueError('Unresolved documentation token')
        (resources/filename).write_text(text)

if __name__=='__main__':
    generate(*sys.argv[1:])
