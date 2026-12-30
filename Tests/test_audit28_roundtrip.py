"""Cross-path canary: preserve a synthetic book through HTML → EPUB → EPUB."""
from pathlib import Path
import os
import posixpath
import subprocess
import unittest
from urllib.parse import unquote
from xml.etree import ElementTree as ET
import zipfile

import test_folio as fb


def inspect(case, path):
    with zipfile.ZipFile(path) as book:
        case.assertIsNone(book.testzip())
        files = {f.filename: book.read(f) for f in book.infolist() if not f.is_dir()}
    docs = {name: ET.fromstring(raw) for name, raw in files.items() if name.endswith('.xhtml')}
    paragraphs = [(p, ''.join(p.itertext()).strip()) for doc in docs.values() for p in doc.iter(fb.H+'p')]
    for label in ('First printed line.', 'Second printed line.', 'Retain the original italic.'):
        ps = [p for p, text in paragraphs if text == label]
        case.assertEqual(len(ps), 1, label)
        case.assertNotIn('folio-prose', ps[0].get('class', '').split(), label)
        if 'italic' in label:
            case.assertEqual(ps[0].get('class'), 'p1', label)
    urls = [a.get('href') for doc in docs.values() for a in doc.iter(fb.H+'a')]
    case.assertIn('https://archiveofourown.org/works/123#comments', urls)
    case.assertTrue(any(doc.find('.//{http://www.w3.org/2000/svg}path') is not None
                        and 'afterword' in name.lower() for name, doc in docs.items()))
    # Check that the selected alternative isn't merely present in the ZIP: it
    # actually has to be the image referenced by the chapter.
    selected = [(name, img) for name, doc in docs.items() for img in doc.iter(fb.H+'img')
                if img.get('alt') == 'Fallback illustration']
    case.assertEqual(len(selected), 1, 'A usable local image must not become a placeholder')
    name, img = selected[0]
    imagepath = posixpath.normpath(posixpath.join(posixpath.dirname(name), unquote(img.get('src', ''))))
    case.assertIn(imagepath, files)
    case.assertTrue(files[imagepath].startswith(b'\x89PNG\r\n\x1a\n'))
    opf = ET.fromstring(files['EPUB/content.opf'])
    case.assertEqual(opf.findtext('.//'+fb.DC+'language'), 'ru')
    if os.environ.get('EPUBCHECK_JAR'):
        run = subprocess.run([os.environ.get('JAVA','java'), '-jar', os.environ['EPUBCHECK_JAR'], path],
                             capture_output=True, text=True)
        case.assertEqual(run.returncode, 0, run.stdout + run.stderr)
    return files[imagepath]


class RoundTrip(unittest.TestCase):
    def test_html_then_epub_keeps_source_layout_art_and_navigation(self):
        fixture = fb.Books()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        art = fixture.p/'ink,v2.png'
        art.write_bytes(fb.png())
        fixture.html('<p>First printed line.</p><p>Second printed line.</p>'
                     '<p class="p1">Retain the original italic.</p>'
                     '<img src="absent.png" srcset="ink,v2.png 1x" alt="Fallback illustration">'
                     '<a href="https://archiveofourown.org/works/123#comments">Comments on the work</a>',
                     head='<style>.folio-prose{display:none}p[class="p1"]{font-style:italic}</style>',
                     after='<div id="afterword"><h2 class="toc-heading">Afterword</h2>'
                           '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 8 8">'
                           '<path d="M1 1L7 1L4 6Z"/></svg></div>')
        source = fixture.i.read_bytes()
        fixture.runapp('--language','ru')
        first = inspect(self, fixture.o)
        self.assertEqual(source, fixture.i.read_bytes())
        out = fixture.p/'optimized.epub'
        again = fixture.p/'unchanged.epub'
        for src, dst in ((fixture.o,out),(out,again)):
            run = subprocess.run([fb.APP,'--epub',src,dst],capture_output=True,text=True)
            self.assertEqual(run.returncode,0,run.stderr)
            self.assertEqual(first,inspect(self,dst))
            self.assertLessEqual(dst.stat().st_size,24_000_000)
        self.assertEqual(out.read_bytes(),again.read_bytes())


if __name__ == '__main__':
    unittest.main()
