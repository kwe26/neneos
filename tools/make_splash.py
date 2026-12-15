#!/usr/bin/env python3
"""make_splash.py LOGO OUTDIR: the artwork of the NeneOS boot splash.

Writes, at 1x and 2x (for HiDPI screens, suffix "@2x"):
  logo.png        the round logo with a soft glow
  wordmark.png    "NeneOS" (Nene in white, OS in the accent pink)
  spin-NN.png     48 frames of a spinner (a comet arc with a fading tail)
  text-KEY.png    the status lines, so they use the same typeface
Plymouth draws everything else (see nene.script)."""
import math
import os
import sys

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

src, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)

PINK = (255, 143, 177)
WHITE = (246, 240, 247)
GREY = (200, 190, 205)
SS = 4  # supersampling

FONT_DIRS = ['/usr/share/fonts/truetype/ubuntu', '/usr/share/fonts/truetype/dejavu',
             '/usr/share/fonts/TTF', '/usr/share/fonts/truetype']


def font(names, size):
    for d in FONT_DIRS:
        for n in names:
            p = os.path.join(d, n)
            if os.path.exists(p):
                return ImageFont.truetype(p, size)
    return ImageFont.load_default(size)


def bold(size):
    return font(['Ubuntu-M.ttf', 'Ubuntu-B.ttf', 'DejaVuSans-Bold.ttf'], size)


def regular(size):
    return font(['Ubuntu-R.ttf', 'DejaVuSans.ttf'], size)


def circle(d):
    m = Image.new('L', (d * SS, d * SS), 0)
    ImageDraw.Draw(m).ellipse((0, 0, d * SS - 1, d * SS - 1), fill=255)
    return m.resize((d, d), Image.LANCZOS)


def logo(size):
    """Round logo, thin pink ring, soft pink glow around it."""
    pad = size // 4
    ring = max(2, size // 48)
    im = Image.open(src).convert('RGBA')
    side = min(im.size)
    im = im.crop(((im.width - side) // 2, (im.height - side) // 2, (im.width + side) // 2, (im.height + side) // 2))
    inner = size - 2 * ring
    im = im.resize((inner, inner), Image.LANCZOS)
    im.putalpha(ImageChops.multiply(im.getchannel('A'), circle(inner)))
    disc = Image.new('RGBA', (size, size), PINK + (255,))
    disc.putalpha(circle(size))
    disc.alpha_composite(im, (ring, ring))

    canvas = Image.new('RGBA', (size + 2 * pad, size + 2 * pad), (0, 0, 0, 0))
    glow = Image.new('L', canvas.size, 0)
    glow.paste(circle(size), (pad, pad))
    glow = glow.filter(ImageFilter.GaussianBlur(pad / 2.2)).point(lambda v: int(v * 0.55))
    g = Image.new('RGBA', canvas.size, PINK + (0,))
    g.putalpha(glow)
    canvas.alpha_composite(g)
    canvas.alpha_composite(disc, (pad, pad))
    return canvas


def text_image(parts, f, track=0):
    """parts: [(text, colour)], drawn on one line with optional letter spacing."""
    chars = [(ch, col) for t, col in parts for ch in t]
    widths = [f.getlength(ch) + track for ch, _ in chars]
    asc, desc = f.getmetrics()
    w = int(math.ceil(sum(widths) - track)) + 4
    h = asc + desc + 4
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    x = 2
    for (ch, col), cw in zip(chars, widths):
        d.text((x, 2), ch, font=f, fill=col + (255,))
        x += cw
    return im


def spinner_frame(size, angle, stroke):
    """A 270° arc whose tail fades out, rotated to `angle` degrees."""
    S = size * SS
    im = Image.new('RGBA', (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    w = stroke * SS
    box = (w / 2 + SS, w / 2 + SS, S - w / 2 - SS, S - w / 2 - SS)
    # faint track
    d.ellipse(box, outline=(255, 255, 255, 28), width=w)
    steps = 90
    span = 270
    for i in range(steps):
        a0 = angle - span + span * i / steps
        a1 = angle - span + span * (i + 1) / steps + 0.6
        alpha = int(255 * ((i + 1) / steps) ** 1.6)
        d.arc(box, a0, a1, fill=PINK + (alpha,), width=w)
    # rounded head
    r = (S - w - 2 * SS) / 2
    cx = cy = S / 2
    hx = cx + r * math.cos(math.radians(angle))
    hy = cy + r * math.sin(math.radians(angle))
    d.ellipse((hx - w / 2, hy - w / 2, hx + w / 2, hy + w / 2), fill=PINK + (255,))
    return im.resize((size, size), Image.LANCZOS)


STATUS = {
    'boot': 'Starting NeneOS',
    'ready': 'Getting things ready',
    'almost': 'Almost there',
    'shutdown': 'Shutting down',
    'reboot': 'Restarting',
    'update': 'Updating NeneOS',
}

for scale, sfx in ((1, ''), (2, '@2x')):
    logo(112 * scale).save(f'{out}/logo{sfx}.png', optimize=True)
    text_image([('Nene', WHITE), ('OS', PINK)], bold(40 * scale), track=0.5 * scale).save(f'{out}/wordmark{sfx}.png', optimize=True)
    for k, t in STATUS.items():
        text_image([(t, GREY)], regular(16 * scale)).save(f'{out}/text-{k}{sfx}.png', optimize=True)
    for i in range(48):
        spinner_frame(26 * scale, i * 360 / 48 - 90, 3 * scale).save(f'{out}/spin-{i:02d}{sfx}.png', optimize=True)
print('splash artwork written to', out)
