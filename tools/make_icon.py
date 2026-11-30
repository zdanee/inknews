"""Draws inknews/icon.png: 96x96, 1-bit black on white.

A newspaper sheet with a folded corner: an RSS symbol as the headline, a small dithered picture
and grey text lines. Run: .venv/bin/python tools/make_icon.py  (needs Pillow; build.py installs it)
"""
from pathlib import Path

from PIL import Image, ImageDraw

S = 4                                    # drawn 4x larger, then reduced for smooth edges
N = 96 * S
img = Image.new("L", (N, N), 255)
d = ImageDraw.Draw(img)


def r(v):
    return int(round(v * S))


# the sheet: rounded page with a folded top-right corner
x0, y0, x1, y1, fold = 10, 8, 86, 90, 14
page = [(r(x0), r(y0)), (r(x1 - fold), r(y0)), (r(x1), r(y0 + fold)), (r(x1), r(y1)), (r(x0), r(y1))]
d.polygon(page, fill=255, outline=0, width=r(3))
d.polygon([(r(x1 - fold), r(y0)), (r(x1 - fold), r(y0 + fold)), (r(x1), r(y0 + fold))], fill=0)

# headline: the RSS symbol (dot + two arcs) and a thick title bar beside it
hx, hy = 18, 32                          # bottom-left corner of the RSS mark
d.ellipse([r(hx), r(hy - 5), r(hx + 5), r(hy)], fill=0)
for rad in (10, 16):
    d.arc([r(hx - rad), r(hy - rad), r(hx + rad), r(hy + rad)], 270, 360, fill=0, width=r(3))
d.rounded_rectangle([r(38), r(19), r(70), r(25)], radius=r(2), fill=0)
d.rounded_rectangle([r(38), r(28), r(60), r(32)], radius=r(2), fill=0)

# a rule under the headline
d.line([(r(17), r(38)), (r(79), r(38))], fill=0, width=r(2))

# the picture: framed, a vague hill-and-sun scene in grey (dithered below)
px0, py0, px1, py1 = 17, 44, 45, 66
d.rectangle([r(px0), r(py0), r(px1), r(py1)], fill=200, outline=0, width=r(2))
d.ellipse([r(36), r(47), r(42), r(53)], fill=110)
d.polygon([(r(px0 + 1), r(py1 - 1)), (r(26), r(54)), (r(33), r(60)), (r(38), r(56)), (r(px1 - 1), r(py1 - 1))], fill=80)

# text: lines beside the picture and full-width lines below, in grey (so they read as text, lightly)
for y in (45, 51, 57, 63):
    d.rectangle([r(50), r(y), r(79 if y != 63 else 70), r(y + 2)], fill=60)
for y, end in ((71, 79), (77, 79), (83, 62)):
    d.rectangle([r(17), r(y), r(end), r(y + 2)], fill=60)

small = img.resize((96, 96), Image.LANCZOS)
out = small.convert("1")                 # Floyd-Steinberg dithering: greys become dot patterns
dest = Path(__file__).resolve().parent.parent / "inknews" / "icon.png"
out.save(dest)
print(dest)
