"""Crop a reference image, enlarge it and draw a pixel-coordinate grid for tracing.

usage: image_grid.py SRC OUT X0 Y0 X1 Y1 SCALE STEP
"""
import sys
from PIL import Image, ImageDraw

src, out = sys.argv[1:3]
x0, y0, x1, y1, s, st = (int(v) for v in sys.argv[3:9])
im = Image.open(src).convert("RGB").crop((x0, y0, x1, y1)).resize(((x1 - x0) * s, (y1 - y0) * s), 3)
d = ImageDraw.Draw(im)
for x in range((x0 + st - 1) // st * st, x1, st):
    d.line([((x - x0) * s, 0), ((x - x0) * s, im.height)], fill=(255, 110, 110), width=1)
    d.text(((x - x0) * s + 2, 1), str(x), fill=(200, 0, 0))
for y in range((y0 + st - 1) // st * st, y1, st):
    d.line([(0, (y - y0) * s), (im.width, (y - y0) * s)], fill=(110, 110, 255), width=1)
    d.text((1, (y - y0) * s + 1), str(y), fill=(0, 0, 200))
im.save(out)
