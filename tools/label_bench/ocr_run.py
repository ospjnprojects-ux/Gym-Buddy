"""Run one OCR engine + one pre-processing variant over the 6 label photos.

One process per (engine, variant) so peak RAM is measured cleanly (psutil peak_wset).
Writes raw/<engine>__<variant>__<photo>.json (boxes, text, score) and
raw/<engine>__<variant>__timing.json.

usage: python ocr_run.py <engine> <variant>
  engine : rapid_v4 (rapidocr-onnxruntime, PP-OCRv4 mobile, models inside the wheel)
           rapid_v5m (rapidocr 3.x, PP-OCRv5 mobile)  rapid_v5s (rapidocr 3.x, PP-OCRv5 server det+rec)
  variant: raw | gray | up15 | deskew | combo   (combo = gray + up15 + deskew)
"""
import json
import math
import os
import sys
import time

import cv2
import numpy as np
import psutil

HERE = os.path.dirname(os.path.abspath(__file__))
PHOTOS = os.path.join(HERE, "photos")
RAW = os.path.join(HERE, "raw")
os.makedirs(RAW, exist_ok=True)

LABELS = [f for f in sorted(os.listdir(PHOTOS)) if f.endswith(("_nutrition.jpg", "_ingredients.jpg"))]


def proc_mb():
    mi = psutil.Process().memory_info()
    return mi.rss / 1e6, getattr(mi, "peak_wset", mi.rss) / 1e6


# ---------------- pre-processing ----------------
def gray_contrast(img):
    g = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    clahe = cv2.createCLAHE(clipLimit=2.5, tileGridSize=(8, 8))
    g = clahe.apply(g)
    return cv2.cvtColor(g, cv2.COLOR_GRAY2BGR)


def upscale(img, f=1.5):
    return cv2.resize(img, None, fx=f, fy=f, interpolation=cv2.INTER_CUBIC)


def angle_from_raw(photo):
    """Deskew angle = median text-line angle of the RAW run of the same engine (2-pass pipeline)."""
    p = os.path.join(RAW, f"{ENGINE}__raw__{photo}.json")
    if not os.path.exists(p):
        return 0.0
    items = json.load(open(p, encoding="utf-8"))["items"]
    angs, wts = [], []
    for it in items:
        b = np.array(it["box"], dtype=float)
        dx, dy = b[1] - b[0]
        w = math.hypot(dx, dy)
        if w < 40:
            continue
        angs.append(math.degrees(math.atan2(dy, dx)))
        wts.append(w)
    if not angs:
        return 0.0
    order = np.argsort(angs)
    angs = np.array(angs)[order]
    wts = np.cumsum(np.array(wts)[order])
    return float(angs[np.searchsorted(wts, wts[-1] / 2)])


def rotate(img, deg):
    if abs(deg) < 0.3:
        return img
    h, w = img.shape[:2]
    m = cv2.getRotationMatrix2D((w / 2, h / 2), deg, 1.0)
    cos, sin = abs(m[0, 0]), abs(m[0, 1])
    nw, nh = int(h * sin + w * cos), int(h * cos + w * sin)
    m[0, 2] += nw / 2 - w / 2
    m[1, 2] += nh / 2 - h / 2
    return cv2.warpAffine(img, m, (nw, nh), flags=cv2.INTER_CUBIC, borderValue=(255, 255, 255))


def prep(img, variant, photo):
    if variant == "raw":
        return img, 0.0
    ang = 0.0
    if variant in ("gray", "combo"):
        img = gray_contrast(img)
    if variant in ("deskew", "combo"):
        ang = angle_from_raw(photo)
        img = rotate(img, ang)
    if variant in ("up15", "combo"):
        img = upscale(img)
    return img, ang


# ---------------- engines ----------------
def make_engine(name):
    if name == "rapid_v4":
        from rapidocr_onnxruntime import RapidOCR
        eng = RapidOCR()

        def run(img):
            res, _ = eng(img)
            return [(r[0], r[1], float(r[2])) for r in (res or [])]
        return run
    combos = {"rapid_v5m": ("PPOCRV5", "MOBILE"), "rapid_v5s": ("PPOCRV5", "SERVER"),
              "rapid_v6s": ("PPOCRV6", "SMALL"), "rapid_v6m": ("PPOCRV6", "MEDIUM"),
              "rapid_v6t": ("PPOCRV6", "TINY"), "rapid_v6s_lo": ("PPOCRV6", "SMALL")}
    if name in combos:
        from rapidocr import RapidOCR
        from rapidocr.utils.typings import ModelType, OCRVersion
        ver = getattr(OCRVersion, combos[name][0])
        mt = getattr(ModelType, combos[name][1])
        params = {
            "Det.ocr_version": ver, "Det.model_type": mt,
            "Rec.ocr_version": ver, "Rec.model_type": mt,
        }
        if name.endswith("_lo"):  # more sensitive text detector (faint / glare lines)
            params.update({"Det.thresh": 0.2, "Det.box_thresh": 0.35, "Det.unclip_ratio": 1.8})
        eng = RapidOCR(params=params)

        def run(img):
            r = eng(img)
            if r.boxes is None:
                return []
            return [(b.tolist(), t, float(s)) for b, t, s in zip(r.boxes, r.txts, r.scores)]
        return run
    raise SystemExit("unknown engine " + name)


if __name__ == "__main__":
    ENGINE, VARIANT = sys.argv[1], sys.argv[2]
    only = sys.argv[3:]  # optional photo subset
    free = psutil.virtual_memory().available / 1e6
    print(f"free RAM before load: {free:.0f} MB", flush=True)
    t0 = time.perf_counter()
    run = make_engine(ENGINE)
    load_s = time.perf_counter() - t0
    rss_after_load, _ = proc_mb()
    timing = {"engine": ENGINE, "variant": VARIANT, "load_s": round(load_s, 2),
              "rss_after_load_mb": round(rss_after_load), "photos": {}}
    for f in LABELS:
        photo = f[:-4]
        if only and photo not in only:
            continue
        img = cv2.imread(os.path.join(PHOTOS, f))
        t1 = time.perf_counter()
        im2, ang = prep(img, VARIANT, photo)
        items = run(im2)
        dt = time.perf_counter() - t1
        out = {"engine": ENGINE, "variant": VARIANT, "photo": photo, "deskew_deg": ang,
               "size": [int(im2.shape[1]), int(im2.shape[0])], "seconds": round(dt, 2),
               "items": [{"box": [[float(x), float(y)] for x, y in box], "text": t, "score": round(s, 3)}
                         for box, t, s in items]}
        with open(os.path.join(RAW, f"{ENGINE}__{VARIANT}__{photo}.json"), "w", encoding="utf-8") as fh:
            json.dump(out, fh, ensure_ascii=False, indent=1)
        timing["photos"][photo] = round(dt, 2)
        print(f"{photo}: {dt:.2f}s  {len(items)} boxes", flush=True)
    rss, peak = proc_mb()
    timing["peak_mb"] = round(peak)
    timing["rss_end_mb"] = round(rss)
    with open(os.path.join(RAW, f"{ENGINE}__{VARIANT}__timing.json"), "w", encoding="utf-8") as fh:
        json.dump(timing, fh, indent=1)
    print(json.dumps(timing), flush=True)
