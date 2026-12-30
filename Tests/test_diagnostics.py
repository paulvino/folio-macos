"""Offline diagnostic integration. Always use a new, isolated macOS home."""
import os
from pathlib import Path
import subprocess
import tempfile
import time
import uuid
import zipfile
import xml.etree.ElementTree as ET

from test_folio import APP, Books, OPF, ROOT
from test_recovery import bin as fixture


def run():
    book = Books()
    book.setUp()
    try:
        with tempfile.TemporaryDirectory() as home:
            history = Path(home)/'Library/Application Support/app.folio.htmltoepub/Operations'
            env = dict(os.environ, CFFIXED_USER_HOME=home)

            def call(*args, expected=0, binary=APP):
                r = subprocess.run([binary, *args], env=env, capture_output=True, timeout=30)
                assert r.returncode == expected, (r.returncode, r.stderr.decode())
                return r.stdout.decode()

            def report(*words):
                text = call('--diagnostics')
                assert len(text.encode()) <= 32768 and text.endswith('\n')
                assert all(word in text for word in words), text[:2000]
                return text

            def simulate(mode, code=0):
                return call(book.i, book.p/'output', '1', mode, binary=fixture, expected=code)

            def convert(*args, expected=0):
                call('--convert', book.i, book.o, *args, expected=expected)

            book.i = book.p/'MarkerFolder'/'MarkerFilename.html'
            book.i.parent.mkdir()
            book.html('<p>MarkerBody</p>')
            convert('--cover', ROOT/'Tests/cover.avif', '--author', 'MarkerAuthor')
            assert history.is_dir() and len(list(history.glob('*.f1'))) == 1
            text = report('Success', 'Cover and OPF verified', 'Cover written to EPUB',
                          'Kindle display is unknown', 'Atomic save', 'Chapters 1')
            with zipfile.ZipFile(book.o) as z:
                opf = ET.fromstring(z.read('EPUB/content.opf'))
                cover, = [e for e in opf.iter(OPF+'item') if e.get('properties') == 'cover-image']
                assert cover.get('id') == 'cover-image'
                assert cover.get('media-type') in ('image/jpeg', 'image/png')
                assert z.read('EPUB/'+cover.get('href'))
            assert call('--diagnostics', text.splitlines()[0].split()[-1]) == text
            (ROOT/'build/cover-summary.txt').write_text(text)
            book.html('<img src="https://MarkerHost.invalid/first">')
            simulate('gallery')
            rows = call('--history').splitlines()
            assert len(rows) == 3 and rows[1].startswith('Preparing gallery')
            gallery = call('--diagnostics', rows[1].split()[-1])
            assert 'Preparation complete' in gallery and 'Success' in gallery
            assert 'Cover written' in report('Cover selected')
            book.html('<p>MarkerBody<img alt="MarkerAlt"><a href="../MarkerPath">t</a>'
                      '<a href="/works/222">w</a></p>'
                      '<img src="https://MarkerHost.invalid/flaky?token=MarkerSecret">'
                      '<img src="https://MarkerHost.invalid/denied">'
                      '<img src="https://MarkerHost.invalid/manual">')
            book.i.write_text(book.i.read_text().replace('Автор','MarkerAuthor').replace('Книга','MarkerTitle'))
            output = simulate('review')
            assert 'start flaky 2 media.invalid' in output
            text = report('Partial result', 'Temporary failure', 'img #1', 'slot 2', 'attempts 2', 'HTTP 4xx',
                          'Manual retry', 'Empty image', 'Text retained', 'Link restored')
            (ROOT/'build/synthetic.txt').write_text(text)
            simulate('cancel-gallery', 3)
            report('Preparing gallery', 'Cancel')
            simulate('archive', 3)
            report('Packaging EPUB', 'Cancel')
            simulate('interrupt', 17)
            report('No completion recorded', 'Packaging EPUB')
            book.i.write_text('<html>MarkerSecret</html>')
            convert(expected=1)
            report('Parsing book structure', 'Error')
            book.html('<p>MarkerBody</p>')
            book.o.unlink()
            book.o.mkdir()
            convert('--cover', ROOT/'Tests/cover.avif', expected=1)
            assert 'Cover written' not in report('Atomic save', 'Error')
            book.o.rmdir()
            book.html('<img alt="MarkerAlt">'*2500)
            convert()
            text = report('Some events omitted', 'Atomic save')
            assert all(line.endswith('ms') or ' · ' in line or 'bytes' in line or 'limit.' in line
                       for line in text.splitlines())
            for line in call('--history').splitlines():
                data = call('--diagnostics', line.split()[-1]).encode()
                for token in (b'marker', b'https:', b'.invalid', b'archiveofourown', b'.html',
                              b'token=', b'cookie', b'authorization', b'/users/'):
                    assert token not in data.lower()
            for file in history.iterdir():
                data = file.read_bytes()
                assert b'marker' not in data.lower() and 'Marker'.encode('utf-16le') not in data
                assert len(data) <= 68+2048*20
            for _ in range(12):
                simulate('interrupt', 17)
            files = list(history.glob('*.f1'))
            assert len(files) == len(set(call('--history').splitlines())) == 10
            assert sum(f.stat().st_size for f in files) <= 5000000
            old = time.time()-604801
            os.utime(files[0], (old, old))
            huge = history/(str(uuid.uuid4())+'.f1')
            with huge.open('wb') as f:
                f.truncate(5000001)
            assert len(call('--history').splitlines()) == 9
            assert not files[0].exists() and not huge.exists()
            corrupt = history/(str(uuid.uuid4())+'.f1')
            corrupt.write_bytes(b'MarkerSecret'*15)
            assert 'MarkerSecret' not in call('--history')
            call('--diagnostics', corrupt.stem, expected=1)
            call('--clear-history')
            assert not list(history.iterdir()) and not call('--history')
            history.rmdir()
            history.touch()
            book.html('<p>Test</p>')
            convert()
            assert zipfile.is_zipfile(book.o)
            print('Diagnostics: AVIF, links, slots, retries, cancellation, interruption, errors, '
                  'privacy, limits, rotation, deletion and unavailable history OK')
    finally:
        book.doCleanups()


if __name__ == '__main__':
    run()
