#!/usr/bin/env python3
"""Make the lock screen's clock fonts: data/clockfont_<id>.txt (+ data/clockfonts_licenses.txt).

The reader cannot load font files, so the lock screen draws the clock and the date as polygons
(g:polygon, at most 128 points each). This script downloads a set of free (SIL Open Font License)
fonts from the Google Fonts repository, takes the outlines of the characters the clock and the
date need, flattens their curves, simplifies them and writes them as text.

    python3 tools/make_clockfonts.py            # all fonts
    python3 tools/make_clockfonts.py bangers    # only some (ids below)

Standard library only (TrueType 'glyf' fonts). Downloads are cached in tools/.fontcache/.

Each output line:  CHAR <TAB> advance <TAB> contour;contour;...
a contour is '+' (ink) or '-' (a hole) followed by x,y,x,y,... in units of 1/1000 em, y up,
baseline 0. Header lines start with '#': '#font <TAB> id <TAB> label', '#metrics <TAB> digit
height <TAB> cap height <TAB> x-height <TAB> descender'.
"""
import json
import math
import struct
import sys
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = HERE.parent / 'inknews'
CACHE = HERE / '.fontcache'

# id, label shown in the app, Google Fonts folder (ofl/<dir>), preferred file name part
FONTS = [
    ('playfair', 'Serif: Playfair Display', 'playfairdisplay', 'PlayfairDisplay['),
    ('abril', 'Serif, heavy: Abril Fatface', 'abrilfatface', 'Regular'),
    ('cinzel', 'Roman capitals: Cinzel', 'cinzel', 'Cinzel['),
    ('montserrat', 'Sans: Montserrat', 'montserrat', 'Montserrat['),
    ('bebas', 'Sans, condensed: Bebas Neue', 'bebasneue', 'Regular'),
    ('josefin', 'Sans, geometric: Josefin Sans', 'josefinsans', 'JosefinSans['),
    ('bangers', 'Comic: Bangers', 'bangers', 'Regular'),
    ('comicneue', 'Comic, handwritten: Comic Neue', 'comicneue', 'Bold'),
    ('shrikhand', 'Pop art: Shrikhand', 'shrikhand', 'Regular'),
    ('bungee', 'Pop art, sign: Bungee', 'bungee', 'Regular'),
    ('monoton', 'Retro neon: Monoton', 'monoton', 'Regular'),
    ('lobster', 'Script: Lobster', 'lobster', 'Regular'),
    ('pacifico', 'Script, surf: Pacifico', 'pacifico', 'Pacifico'),
    ('fraktur', 'Blackletter: UnifrakturMaguntia', 'unifrakturmaguntia', 'Book'),
    ('orbitron', 'Sci-fi: Orbitron', 'orbitron', 'Orbitron['),
]

CHARS = ('0123456789:' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz' " ,.-/'·")
MAX_PTS = 128          # g:polygon's limit
EM = 1000              # output units per em
TOL = 3.0              # simplification tolerance, output units (1000 = em): ~0.7 px at the largest clock


def fetch(url, dest):
    if dest.exists() and dest.stat().st_size > 0:
        return dest.read_bytes()
    req = urllib.request.Request(url, headers={'User-Agent': 'make_clockfonts'})
    with urllib.request.urlopen(req, timeout=60) as r:
        data = r.read()
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)
    return data


def download(fid, gdir, prefer):
    listing = json.loads(fetch(f'https://api.github.com/repos/google/fonts/contents/ofl/{gdir}',
                               CACHE / f'{gdir}.json'))
    ttfs = [e for e in listing if e['name'].endswith('.ttf') and 'Italic' not in e['name']]
    if not ttfs:
        raise RuntimeError(f'no .ttf in ofl/{gdir}')
    pick = next((e for e in ttfs if prefer in e['name']), ttfs[0])
    font = fetch(pick['download_url'], CACHE / pick['name'])
    lic = next((e for e in listing if e['name'] == 'OFL.txt'), None)
    lic_text = fetch(lic['download_url'], CACHE / f'{gdir}-OFL.txt').decode('utf-8', 'replace') if lic else ''
    return pick['name'], font, lic_text


# ------------------------------------------------------------------ TrueType reading

class TTF:
    def __init__(self, data):
        self.d = data
        n = struct.unpack_from('>H', data, 4)[0]
        self.tables = {}
        for i in range(n):
            tag, _, off, ln = struct.unpack_from('>4sIII', data, 12 + 16 * i)
            self.tables[tag.decode('latin-1')] = (off, ln)
        if 'glyf' not in self.tables:
            raise RuntimeError('not a TrueType (glyf) font')
        h = self.tables['head'][0]
        self.upem = struct.unpack_from('>H', data, h + 18)[0]
        self.long_loca = struct.unpack_from('>h', data, h + 50)[0] == 1
        self.nglyphs = struct.unpack_from('>H', data, self.tables['maxp'][0] + 4)[0]
        self.nhm = struct.unpack_from('>H', data, self.tables['hhea'][0] + 34)[0]
        self.cmap = self._cmap()

    def _cmap(self):
        d, base = self.d, self.tables['cmap'][0]
        n = struct.unpack_from('>H', d, base + 2)[0]
        subs = {}
        for i in range(n):
            pid, eid, off = struct.unpack_from('>HHI', d, base + 4 + 8 * i)
            subs[(pid, eid)] = base + off
        for key in ((3, 10), (0, 4), (3, 1), (0, 3), (0, 6), (0, 1), (0, 0)):
            if key in subs:
                st = subs[key]
                fmt = struct.unpack_from('>H', d, st)[0]
                if fmt == 4:
                    return self._cmap4(st)
                if fmt == 12:
                    return self._cmap12(st)
        raise RuntimeError('no usable cmap')

    def _cmap4(self, st):
        d = self.d
        segx2 = struct.unpack_from('>H', d, st + 6)[0]
        seg = segx2 // 2
        ends = struct.unpack_from(f'>{seg}H', d, st + 14)
        starts = struct.unpack_from(f'>{seg}H', d, st + 16 + segx2)
        deltas = struct.unpack_from(f'>{seg}h', d, st + 16 + 2 * segx2)
        ro_at = st + 16 + 3 * segx2
        ros = struct.unpack_from(f'>{seg}H', d, ro_at)
        m = {}
        for i in range(seg):
            for c in range(starts[i], ends[i] + 1):
                if c == 0xFFFF:
                    continue
                if ros[i] == 0:
                    g = (c + deltas[i]) & 0xFFFF
                else:
                    a = ro_at + 2 * i + ros[i] + 2 * (c - starts[i])
                    g = struct.unpack_from('>H', d, a)[0]
                    if g:
                        g = (g + deltas[i]) & 0xFFFF
                if g:
                    m[c] = g
        return m

    def _cmap12(self, st):
        d = self.d
        n = struct.unpack_from('>I', d, st + 12)[0]
        m = {}
        for i in range(n):
            a, b, g = struct.unpack_from('>III', d, st + 16 + 12 * i)
            for c in range(a, min(b, 0x2FFFF) + 1):
                m[c] = g + c - a
        return m

    def advance(self, g):
        hm = self.tables['hmtx'][0]
        return struct.unpack_from('>H', self.d, hm + 4 * min(g, self.nhm - 1))[0]

    def _loca(self, g):
        lo = self.tables['loca'][0]
        if self.long_loca:
            a, b = struct.unpack_from('>II', self.d, lo + 4 * g)
        else:
            a, b = (v * 2 for v in struct.unpack_from('>HH', self.d, lo + 2 * g))
        return a, b

    def contours(self, g, depth=0):
        """Contours of glyph g: lists of (x, y, on_curve)."""
        a, b = self._loca(g)
        if a == b or depth > 8:
            return []
        d, p = self.d, self.tables['glyf'][0] + a
        nc = struct.unpack_from('>h', d, p)[0]
        if nc >= 0:
            return self._simple(p, nc)
        out, q = [], p + 10
        while True:
            flags, gi = struct.unpack_from('>HH', d, q)
            q += 4
            if flags & 1:
                dx, dy = struct.unpack_from('>hh', d, q); q += 4
            else:
                dx, dy = struct.unpack_from('>bb', d, q); q += 2
            if not flags & 2:
                dx = dy = 0          # point matching: rare, ignored
            xx, xy, yx, yy = 1.0, 0.0, 0.0, 1.0
            if flags & 8:
                xx = yy = struct.unpack_from('>h', d, q)[0] / 16384; q += 2
            elif flags & 0x40:
                xx, yy = (v / 16384 for v in struct.unpack_from('>hh', d, q)); q += 4
            elif flags & 0x80:
                xx, xy, yx, yy = (v / 16384 for v in struct.unpack_from('>hhhh', d, q)); q += 8
            for c in self.contours(gi, depth + 1):
                out.append([(x * xx + y * yx + dx, x * xy + y * yy + dy, on) for x, y, on in c])
            if not flags & 0x20:
                break
        return out

    def _simple(self, p, nc):
        d = self.d
        ends = struct.unpack_from(f'>{nc}H', d, p + 10)
        n = ends[-1] + 1 if nc else 0
        q = p + 10 + 2 * nc
        q += 2 + struct.unpack_from('>H', d, q)[0]
        flags = []
        while len(flags) < n:
            f = d[q]; q += 1
            flags.append(f)
            if f & 8:
                r = d[q]; q += 1
                flags.extend([f] * r)
        flags = flags[:n]

        def coords(short_bit, same_bit):
            nonlocal q
            v, out = 0, []
            for f in flags:
                if f & short_bit:
                    dv = d[q]; q += 1
                    v += dv if f & same_bit else -dv
                elif not f & same_bit:
                    v += struct.unpack_from('>h', d, q)[0]; q += 2
                out.append(v)
            return out
        xs = coords(2, 16)
        ys = coords(4, 32)
        res, start = [], 0
        for e in ends:
            res.append([(xs[i], ys[i], bool(flags[i] & 1)) for i in range(start, e + 1)])
            start = e + 1
        return res


# ------------------------------------------------------------------ outlines to polygons

def flatten(contour, step):
    """TrueType quadratic contour -> list of (x, y) points."""
    pts = list(contour)
    if not pts:
        return []
    if not any(on for _, _, on in pts):
        x0, y0, _ = pts[0]; x1, y1, _ = pts[1 % len(pts)]
        pts.insert(0, ((x0 + x1) / 2, (y0 + y1) / 2, True))
    while not pts[0][2]:
        pts.append(pts.pop(0))
    full = []
    n = len(pts)
    for i in range(n):
        full.append(pts[i])
        a, b = pts[i], pts[(i + 1) % n]
        if not a[2] and not b[2]:
            full.append(((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, True))
    out = []
    cur = full[0]
    out.append((cur[0], cur[1]))
    i, m = 1, len(full)
    while i <= m:
        p = full[i % m]
        if p[2]:
            out.append((p[0], p[1])); cur = p; i += 1
        else:
            e = full[(i + 1) % m]
            ln = math.dist(cur[:2], p[:2]) + math.dist(p[:2], e[:2])
            k = max(2, int(math.ceil(ln / step)))
            for s in range(1, k + 1):
                t = s / k
                u = 1 - t
                out.append((u * u * cur[0] + 2 * u * t * p[0] + t * t * e[0],
                            u * u * cur[1] + 2 * u * t * p[1] + t * t * e[1]))
            cur = e; i += 2
    if len(out) > 1 and math.dist(out[0], out[-1]) < 1e-6:
        out.pop()
    return out


def rdp(pts, tol):
    if len(pts) < 3:
        return pts[:]
    keep = [False] * len(pts)
    keep[0] = keep[-1] = True
    stack = [(0, len(pts) - 1)]
    while stack:
        a, b = stack.pop()
        ax, ay = pts[a]; bx, by = pts[b]
        dx, dy = bx - ax, by - ay
        ln = math.hypot(dx, dy)
        best, bi = -1.0, -1
        for i in range(a + 1, b):
            px, py = pts[i]
            dd = abs(dy * (px - ax) - dx * (py - ay)) / ln if ln else math.hypot(px - ax, py - ay)
            if dd > best:
                best, bi = dd, i
        if best > tol:
            keep[bi] = True
            stack += [(a, bi), (bi, b)]
    return [p for p, k in zip(pts, keep) if k]


def simplify_closed(pts, tol):
    if len(pts) < 4:
        return pts
    # split the ring at its farthest point from the first, so both halves are open paths
    far = max(range(len(pts)), key=lambda i: math.dist(pts[0], pts[i]))
    a = rdp(pts[:far + 1], tol)
    b = rdp(pts[far:] + [pts[0]], tol)
    return a[:-1] + b[:-1]


def area(pts):
    return sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1]
               for i in range(len(pts))) / 2


def glyph_polys(font, ch, scale):
    g = font.cmap.get(ord(ch))
    if g is None:
        return None
    adv = round(font.advance(g) * scale)
    rings = []
    for c in font.contours(g):
        pts = [(x * scale, y * scale) for x, y in flatten(c, 6.0 / scale)]
        tol = TOL
        simp = simplify_closed(pts, tol)
        while len(simp) > MAX_PTS:
            tol *= 1.4
            simp = simplify_closed(pts, tol)
        simp = [(round(x), round(y)) for x, y in simp]
        dedup = [p for i, p in enumerate(simp) if p != simp[i - 1]]
        if len(dedup) >= 3 and abs(area(dedup)) >= 4:
            rings.append(dedup)
    if not rings:
        return adv, []
    # ink or hole: the same turning direction as the largest contour is ink (robust to fonts with
    # reversed contours and to overlapping contours of variable fonts)
    ref = max(rings, key=lambda r: abs(area(r)))
    sign = 1 if area(ref) > 0 else -1
    out = []
    for r in rings:
        ink = (area(r) > 0) == (sign > 0)
        out.append(('+' if ink else '-', r))
    out.sort(key=lambda t: t[0] == '-')          # ink first, then holes
    return adv, out


def build(fid, label, gdir, prefer):
    fname, data, lic = download(fid, gdir, prefer)
    font = TTF(data)
    scale = EM / font.upem
    lines = [f'#font\t{fid}\t{label}', f'#source\tGoogle Fonts ofl/{gdir}/{fname} (SIL Open Font License 1.1)']
    rows, tops = [], {}
    for ch in CHARS:
        r = glyph_polys(font, ch, scale)
        if r is None:
            continue
        adv, polys = r
        if polys:
            tops[ch] = (max(y for _, ring in polys for _, y in ring), min(y for _, ring in polys for _, y in ring))
        enc = ';'.join(s + ','.join(f'{x},{y}' for x, y in ring) for s, ring in polys)
        rows.append(f'{ch}\t{adv}\t{enc}')
    dig = round(sum(tops[c][0] for c in '0123456789' if c in tops) / max(1, sum(c in tops for c in '0123456789')))
    cap = tops.get('H', (dig, 0))[0]
    xh = tops.get('x', (round(cap * 0.7), 0))[0]
    desc = min([tops[c][1] for c in 'gjpqy' if c in tops] or [-200])
    lines.append(f'#metrics\t{dig}\t{cap}\t{xh}\t{desc}')
    text = '\n'.join(lines + rows) + '\n'
    (APP / 'data' / f'clockfont_{fid}.txt').write_text(text, encoding='utf-8')
    copyright_line = next((l.strip() for l in lic.splitlines() if l.strip().lower().startswith('copyright')), '')
    print(f'{fid:12s} {fname:40s} {len(text) // 1024:4d} KB  {len(rows)} glyphs')
    return f'{label} -- ofl/{gdir}/{fname}\n  {copyright_line}\n  SIL Open Font License 1.1: https://openfontlicense.org\n'


def main():
    want = set(sys.argv[1:])
    unknown = want - {f[0] for f in FONTS}
    if unknown:
        sys.exit('unknown font ids: ' + ', '.join(sorted(unknown)) + '\nknown: ' + ', '.join(f[0] for f in FONTS))
    notices = []
    for f in FONTS:
        if want and f[0] not in want:
            continue
        try:
            notices.append(build(*f))
        except Exception as e:                                        # one bad font must not stop the rest
            print(f'{f[0]}: FAILED: {e}')
    if not want:
        head = ('The lock screen clock fonts (data/clockfont_*.txt) are outlines taken from these fonts,\n'
                'by tools/make_clockfonts.py. Each is licensed under the SIL Open Font License 1.1.\n\n')
        (APP / 'data' / 'clockfonts_licenses.txt').write_text(head + '\n'.join(notices), encoding='utf-8')


if __name__ == '__main__':
    main()
