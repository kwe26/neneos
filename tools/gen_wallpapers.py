#!/usr/bin/env python3
"""Generate NeneOS wallpapers (pre-rendered so software GL never has to draw big gradients)."""
import math, random, sys, os
from PIL import Image, ImageDraw, ImageFilter

W, H = 1920, 1080
out = sys.argv[1] if len(sys.argv) > 1 else "app/assets/wallpapers"
logo_path = sys.argv[2] if len(sys.argv) > 2 else "assets/nene.png"
os.makedirs(out, exist_ok=True)

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def gradient(stops, angle=90):
    """Linear gradient; stops = [(pos, (r,g,b)), ...]. Small noise avoids banding."""
    img = Image.new("RGB", (W, H))
    px = img.load()
    rad = math.radians(angle)
    dx, dy = math.cos(rad), math.sin(rad)
    span = abs(W * dx) + abs(H * dy)
    rnd = random.Random(7)
    for y in range(H):
        for x in range(0, W):
            t = ((x - W / 2) * dx + (y - H / 2) * dy) / span + 0.5
            t = min(max(t, 0), 1)
            for i in range(len(stops) - 1):
                if stops[i][0] <= t <= stops[i + 1][0]:
                    lt = (t - stops[i][0]) / max(stops[i + 1][0] - stops[i][0], 1e-6)
                    c = lerp(stops[i][1], stops[i + 1][1], lt)
                    break
            n = rnd.randint(-2, 2)
            px[x, y] = (max(0, min(255, c[0] + n)), max(0, min(255, c[1] + n)), max(0, min(255, c[2] + n)))
    return img

def blobs(img, items):
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for (cx, cy, r, color, a) in items:
        d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=color + (a,))
    layer = layer.filter(ImageFilter.GaussianBlur(160))
    img = img.convert("RGBA"); img.alpha_composite(layer)
    return img.convert("RGB")

walls = {}
walls["nene"] = blobs(gradient([(0, (30, 18, 40)), (1, (12, 9, 18))], 100),
                      [(1500, 250, 380, (255, 110, 160), 90), (300, 900, 420, (120, 80, 220), 80)])
walls["sakura"] = blobs(gradient([(0, (255, 214, 226)), (0.6, (247, 160, 190)), (1, (190, 120, 200))], 120),
                        [(400, 300, 300, (255, 255, 255), 120), (1600, 800, 380, (255, 120, 170), 110)])
walls["midnight"] = blobs(gradient([(0, (8, 12, 30)), (1, (2, 3, 10))], 90),
                          [(960, 1100, 600, (60, 90, 255), 90), (200, 100, 300, (140, 60, 255), 70)])
walls["ocean"] = blobs(gradient([(0, (0, 60, 110)), (0.5, (0, 120, 160)), (1, (0, 190, 190))], 60),
                       [(1500, 200, 400, (120, 240, 255), 90)])
walls["aurora"] = blobs(gradient([(0, (6, 18, 26)), (1, (4, 8, 14))], 90),
                        [(500, 400, 380, (40, 255, 170), 110), (1300, 300, 420, (110, 80, 255), 110), (1700, 700, 300, (255, 80, 200), 80)])
walls["sunset"] = blobs(gradient([(0, (255, 170, 90)), (0.5, (240, 90, 110)), (1, (80, 40, 120))], 90),
                        [(960, 700, 300, (255, 220, 120), 140)])

# nene wallpaper gets the logo
logo = Image.open(logo_path).convert("RGBA")
h = int(H * 0.36)
logo = logo.resize((int(logo.width * h / logo.height), h), Image.LANCZOS)
mask = Image.new("L", logo.size, 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, logo.width, logo.height), radius=48, fill=255)
la = logo.split()[3]
from PIL import ImageChops
logo.putalpha(ImageChops.multiply(la, mask))
shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
pos = ((W - logo.width) // 2, (H - logo.height) // 2 - 60)
ImageDraw.Draw(shadow).rounded_rectangle((pos[0] + 10, pos[1] + 24, pos[0] + logo.width + 10, pos[1] + logo.height + 24), radius=48, fill=(0, 0, 0, 140))
shadow = shadow.filter(ImageFilter.GaussianBlur(30))
n = walls["nene"].convert("RGBA"); n.alpha_composite(shadow); n.alpha_composite(logo, pos)
walls["nene"] = n.convert("RGB")

for name, img in walls.items():
    img.save(f"{out}/{name}.jpg", quality=90, optimize=True, progressive=True)
    img.resize((320, 180), Image.LANCZOS).save(f"{out}/{name}_thumb.jpg", quality=85)
    print(name)


def make_lock_variants(out_dir):
    """Small, heavily blurred copies used behind the lock / sign-in screen."""
    import glob
    from PIL import Image, ImageFilter
    for path in sorted(glob.glob(os.path.join(out_dir, "*.jpg"))):
        if path.endswith(("_thumb.jpg", "_blur.jpg")):
            continue
        im = Image.open(path).convert("RGB").resize((480, 270), Image.LANCZOS)
        im = im.filter(ImageFilter.GaussianBlur(10))
        im.save(path[:-4] + "_blur.jpg", quality=88)


make_lock_variants(out)
