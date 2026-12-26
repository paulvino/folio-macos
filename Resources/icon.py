"""Folio icon – two curved leaves and a ribbon, drawn in normalized coordinates."""
import struct
import sys
import zlib
from pathlib import Path


def paint(x, y):
    u, v = abs(x - .5), abs(y - .5)
    if max(u - .24, 0)**2 + max(v - .24, 0)**2 > .18**2:
        return (0, 0, 0, 0)
    # A shallow arch on each side of the spine.
    edge = .32 - .075 * (1 - (u / .145 - 1)**2)
    if .012 < u < .29:
        if .61 < x < .70 and edge <= y < .51 - abs(x - .655):
            return (248, 127, 65, 255)
        if edge <= y < edge + .39:
            return (255, 249, 224, 255) if x > .5 else (199, 236, 228, 255)
        if edge + .413 <= y < edge + .448:
            return (106, 210, 197, 255)
    return (20, int(133 - 85*y), int(148 - 55*y), 255)


def chunk(tag, payload):
    return struct.pack('>I', len(payload)) + tag + payload + struct.pack('>I', zlib.crc32(tag + payload))


def render(n):
    k = 4 if n <= 128 else 2
    raw = bytearray()
    for row in range(n):
        raw.append(0)
        for col in range(n):
            pixels = [paint((col+(i+.5)/k)/n, (row+(j+.5)/k)/n)
                      for i in range(k) for j in range(k)]
            r, g, b, a = map(sum, zip(*pixels))
            count = max(1, a // 255)
            raw.extend((r//count, g//count, b//count, a//(k*k)))
    header = struct.pack('>IIBBBBB', n, n, 8, 6, 0, 0, 0)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header)
            + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


if __name__ == '__main__':
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    sizes = {}
    for pt in (16, 32, 128, 256, 512):
        for scale, suffix in ((1, ''), (2, '@2x')):
            n = pt * scale
            if n not in sizes:
                sizes[n] = render(n)
            (folder / f'icon_{pt}x{pt}{suffix}.png').write_bytes(sizes[n])
