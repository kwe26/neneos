#!/usr/bin/env python3
"""round_logo.py IN OUT [SIZE]: centre-crop IN to a square, mask it to a
smooth circle with a pink ring, and save OUT as a transparent PNG."""
import sys
from PIL import Image, ImageChops, ImageDraw

src, dst = sys.argv[1], sys.argv[2]
size = int(sys.argv[3]) if len(sys.argv) > 3 else 512
ring = max(4, size // 40)
SS = 4

def circle(d):
    m = Image.new("L", (d * SS, d * SS), 0)
    ImageDraw.Draw(m).ellipse((0, 0, d * SS - 1, d * SS - 1), fill=255)
    return m.resize((d, d), Image.LANCZOS)

im = Image.open(src).convert("RGBA")
side = min(im.size)
im = im.crop(((im.width - side) // 2, (im.height - side) // 2,
              (im.width + side) // 2, (im.height + side) // 2))
inner = size - 2 * ring
im = im.resize((inner, inner), Image.LANCZOS)
im.putalpha(ImageChops.multiply(im.getchannel("A"), circle(inner)))

out = Image.new("RGBA", (size, size), (255, 143, 177, 255))
out.putalpha(circle(size))
out.alpha_composite(im, (ring, ring))
out.save(dst, optimize=True)
