"""Product cut-out + studio composite benchmark.

usage: python cutout.py <rembg_model> [image names...]
  models tried: u2net, isnet-general-use, u2netp, silueta
Writes into out/:
  <img>__<model>__cut.webp   RGBA cut-out (alpha = model mask)
  <img>__<model>__comp.png / .webp   composite on soft neutral background, contact shadow, gentle glow/bloom
  <img>__<model>__sheet.jpg  original | mask | composite side by side (for viewing)
  timing_cutout_<model>.json
"""
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
os.environ.setdefault("U2NET_HOME", os.path.join(HERE, "models"))  # model files stay in our folder

import numpy as np
import psutil
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps

PHOTOS = os.path.join(HERE, "photos")
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)
DEFAULT_IMGS = ["034340570480_product", "8904089996464_product", "8906144570510_product",
                "034340570480_nutrition"]  # last one = label photo of a bottle held in a hand

CANVAS = 1024


def background(size):
    """Soft neutral studio sweep: warm light grey, lighter in the middle."""
    w = h = size
    y = np.linspace(0, 1, h)[:, None]
    x = np.linspace(-1, 1, w)[None, :]
    top = np.array([246, 245, 243], float)
    bot = np.array([226, 223, 219], float)
    base = top * (1 - y[..., None]) + bot * y[..., None]
    r = np.sqrt(x ** 2 + ((y - 0.45) * 1.6) ** 2)
    light = np.clip(1 - r, 0, 1)[..., None] * 10
    img = np.clip(base + light, 0, 255).astype(np.uint8)
    img = np.broadcast_to(img, (h, w, 3)).copy()
    return Image.fromarray(img, "RGB")


def clean_alpha(a):
    """Light clean-up: keep the largest blob, soften the edge by 1 px."""
    from scipy import ndimage
    arr = np.asarray(a, dtype=np.uint8)
    hard = arr > 127
    lab, n = ndimage.label(hard)
    if n > 1:
        sizes = ndimage.sum(hard, lab, range(1, n + 1))
        keep = 1 + int(np.argmax(sizes))
        # keep the main blob + anything > 15% of it (e.g. a separate cap)
        big = [i + 1 for i, s in enumerate(sizes) if s >= 0.15 * sizes.max()]
        mask = np.isin(lab, big)
        mask = ndimage.binary_dilation(mask, iterations=3)
        arr = np.where(mask, arr, 0).astype(np.uint8)
    return Image.fromarray(arr, "L").filter(ImageFilter.GaussianBlur(0.8))


def composite(rgb, alpha):
    bbox = alpha.point(lambda v: 255 if v > 25 else 0).getbbox()
    if bbox is None:
        return None, None
    subj = rgb.crop(bbox)
    a = alpha.crop(bbox)
    sw, sh = subj.size
    scale = min(CANVAS * 0.80 / sh, CANVAS * 0.78 / sw)
    nw, nh = max(1, int(sw * scale)), max(1, int(sh * scale))
    subj = subj.resize((nw, nh), Image.LANCZOS)
    a = a.resize((nw, nh), Image.LANCZOS)
    ox = (CANVAS - nw) // 2
    flat = sw > 1.2 * sh  # lying product (pouch on a table): centre it, shadow under the whole silhouette
    floor_y = int(CANVAS * 0.90) if not flat else (CANVAS + nh) // 2 + int(CANVAS * 0.04)
    oy = floor_y - nh

    canvas = background(CANVAS).convert("RGBA")

    # 1) glow: soft white halo from the silhouette (behind the product)
    glow = Image.new("L", (CANVAS, CANVAS), 0)
    glow.paste(a, (ox, oy))
    glow = glow.filter(ImageFilter.GaussianBlur(CANVAS * 0.035))
    glow = glow.point(lambda v: int(v * 0.55))
    canvas = Image.composite(Image.new("RGBA", canvas.size, (255, 255, 255, 255)), canvas, glow)

    # 2) contact shadow: tight dark ellipse at the base + wider soft one
    bottom_row = np.asarray(a)[-max(3, nh // 40):, :]
    cols = np.where(bottom_row.max(axis=0) > 60)[0]
    if len(cols):
        bx0, bx1 = float(ox + cols.min()), float(ox + cols.max())
    else:
        bx0, bx1 = float(ox + nw * 0.2), float(ox + nw * 0.8)
    bw = bx1 - bx0
    sh_l = Image.new("L", (CANVAS, CANVAS), 0)
    d = ImageDraw.Draw(sh_l)
    d.ellipse([bx0 - bw * 0.15, floor_y - bw * 0.06, bx1 + bw * 0.15, floor_y + bw * 0.08], fill=150)
    sh_l = sh_l.filter(ImageFilter.GaussianBlur(max(4, bw * 0.10)))
    tight = Image.new("L", (CANVAS, CANVAS), 0)
    d = ImageDraw.Draw(tight)
    d.ellipse([bx0 + bw * 0.03, floor_y - bw * 0.025, bx1 - bw * 0.03, floor_y + bw * 0.03], fill=190)
    tight = tight.filter(ImageFilter.GaussianBlur(max(2, bw * 0.03)))
    shadow = ImageChops.lighter(sh_l, tight)
    if flat:
        drop = Image.new("L", (CANVAS, CANVAS), 0)
        drop.paste(a, (ox + int(nw * 0.01), oy + int(nh * 0.06)))
        drop = drop.filter(ImageFilter.GaussianBlur(CANVAS * 0.018)).point(lambda v: int(v * 0.45))
        shadow = drop
    canvas = Image.composite(Image.new("RGBA", canvas.size, (70, 62, 55, 255)), canvas, shadow)

    # 3) product, with a gentle bloom on its highlights
    s = subj.convert("RGB")
    lum = ImageOps.grayscale(s)
    hi = lum.point(lambda v: 0 if v < 215 else int((v - 215) * 255 / 40))
    bloom = Image.composite(s, Image.new("RGB", s.size, 0), hi).filter(ImageFilter.GaussianBlur(6))
    s = ImageChops.add(s, bloom.point(lambda v: int(v * 0.20)))
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    layer.paste(s.convert("RGBA"), (ox, oy))
    lay_a = Image.new("L", canvas.size, 0)
    lay_a.paste(a, (ox, oy))
    layer.putalpha(lay_a)
    canvas = Image.alpha_composite(canvas, layer)
    return canvas.convert("RGB"), (ox, oy, nw, nh)


def sheet(orig, alpha, comp):
    h = 512
    def fit(im):
        return im.resize((int(im.width * h / im.height), h), Image.LANCZOS)
    o = fit(orig.convert("RGB"))
    checker = Image.new("RGB", orig.size, (200, 200, 200))
    cd = ImageDraw.Draw(checker)
    t = 40
    for yy in range(0, orig.height, t):
        for xx in range(0, orig.width, t):
            if (xx // t + yy // t) % 2:
                cd.rectangle([xx, yy, xx + t, yy + t], fill=(150, 150, 150))
    cut = Image.composite(orig.convert("RGB"), checker, alpha)
    m = fit(cut)
    c = fit(comp)
    out = Image.new("RGB", (o.width + m.width + c.width + 20, h), (255, 255, 255))
    out.paste(o, (0, 0)); out.paste(m, (o.width + 10, 0)); out.paste(c, (o.width + m.width + 20, 0))
    return out


def recomposite(model, imgs):
    """Re-do only the composite from saved out/<img>__<model>__cut.webp (no model run)."""
    for name in imgs:
        p = os.path.join(OUT, f"{name}__{model}__cut.webp")
        if not os.path.exists(p):
            continue
        cut = Image.open(p).convert("RGBA")
        rgb, alpha = cut.convert("RGB"), cut.getchannel("A")
        comp, _ = composite(rgb, alpha)
        comp.save(os.path.join(OUT, f"{name}__{model}__comp.png"))
        comp.save(os.path.join(OUT, f"{name}__{model}__comp.webp"), "WEBP", quality=88)
        orig = ImageOps.exif_transpose(Image.open(os.path.join(PHOTOS, name + ".jpg"))).convert("RGB")
        sheet(orig, alpha, comp).save(os.path.join(OUT, f"{name}__{model}__sheet.jpg"), quality=85)
        print("recomposited", name, model)


if __name__ == "__main__":
    if sys.argv[1] == "--recomposite":
        for m in sys.argv[2:]:
            recomposite(m, DEFAULT_IMGS)
        sys.exit(0)
    model = sys.argv[1]
    imgs = sys.argv[2:] or DEFAULT_IMGS
    from rembg import new_session, remove
    t0 = time.perf_counter()
    sess = new_session(model)
    load = time.perf_counter() - t0
    timing = {"model": model, "load_s": round(load, 2), "images": {}}
    for name in imgs:
        orig = Image.open(os.path.join(PHOTOS, name + ".jpg"))
        orig = ImageOps.exif_transpose(orig).convert("RGB")
        t1 = time.perf_counter()
        mask = remove(orig, session=sess, only_mask=True, post_process_mask=True)
        dt = time.perf_counter() - t1
        alpha = clean_alpha(mask.convert("L"))
        cut = orig.copy(); cut.putalpha(alpha)
        cut.save(os.path.join(OUT, f"{name}__{model}__cut.webp"), "WEBP", quality=90)
        comp, _ = composite(orig, alpha)
        if comp is None:
            print(name, "EMPTY MASK"); continue
        comp.save(os.path.join(OUT, f"{name}__{model}__comp.png"))
        comp.save(os.path.join(OUT, f"{name}__{model}__comp.webp"), "WEBP", quality=88)
        sheet(orig, alpha, comp).save(os.path.join(OUT, f"{name}__{model}__sheet.jpg"), quality=85)
        timing["images"][name] = round(dt, 2)
        print(f"{name}: mask {dt:.2f}s", flush=True)
    mi = psutil.Process().memory_info()
    timing["peak_mb"] = round(getattr(mi, "peak_wset", mi.rss) / 1e6)
    json.dump(timing, open(os.path.join(OUT, f"timing_cutout_{model}.json"), "w"), indent=1)
    print(json.dumps(timing))
