"""GymBuddy label worker (ADDENDUM F1.2). Runs in its OWN Python venv (default tools/label_bench/.venv), started by
labels.py as a separate, low-priority process for ONE job, so the server's requirements stay untouched and the
0.5-1 GB the models need is given back the moment the job ends.

    <label venv>/python -I label_worker.py <job.json>

job.json  {"kind": "ocr", "photos": {"nutrition": <path>, "ingredients": <path>}, "result_path": <path>, "threads": 2}
          {"kind": "cutout", "photo": <path>, "out_dir": <dir>, "result_path": <path>, "model_home": <dir>}
          {"kind": "probe", "result_path": <path>, "model_home": <dir>}   (versions + model files, loads nothing)
result    {"ok": true, ...} or {"ok": false, "reason": "<plain words>"} written atomically to result_path.
Exit code 0 = ok, 2 = handled failure (reason in the result), anything else = crash.

Rules: the network is switched off inside this process (models are never downloaded: a missing model is a plain
failure); input photos are only read, never written; outputs go to out_dir only. Engine (F1.0 benchmark): RapidOCR
3.x, PP-OCRv6 small on onnxruntime, raw photo, no pre-processing; cut-out rembg u2net + the benchmark's composite
(soft neutral sweep, contact shadow for standing packs, drop shadow for flat packs, gentle bloom)."""
import json
import os
import socket
import sys
import time

CUT_MAX_SIDE = 2048     # cutout.webp longest side (the original photo is kept untouched)
CANVAS = 1024           # clean.webp size


def _no_network(*_a, **_k):
    raise OSError("network access is disabled in the GymBuddy label worker (models are never downloaded)")


socket.socket.connect = _no_network          # type: ignore[assignment]
socket.socket.connect_ex = _no_network       # type: ignore[assignment]
socket.create_connection = _no_network       # type: ignore[assignment]
socket.getaddrinfo = _no_network             # type: ignore[assignment]


class JobError(Exception):
    """A failure with a plain reason for the owner."""


def _write_result(path: str, d: dict) -> None:
    tmp = path + ".part"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(d, fh, ensure_ascii=False)
    os.replace(tmp, path)


def _peak_mb():
    try:
        import psutil
        mi = psutil.Process().memory_info()
        return round(getattr(mi, "peak_wset", mi.rss) / 1e6)
    except Exception:
        return None


def _version(mod: str):
    try:
        from importlib.metadata import version
        return version(mod)
    except Exception:
        return None


# ------------------------------------------------------------------------ OCR
OCR_MODELS = ("PP-OCRv6_det_small.onnx", "PP-OCRv6_rec_small.onnx")


def _rapidocr_model_dir():
    import importlib.util
    spec = importlib.util.find_spec("rapidocr")
    if spec is None or not spec.origin:
        raise JobError("the OCR engine (rapidocr) is not installed in the label venv")
    return os.path.join(os.path.dirname(spec.origin), "models")


def make_ocr(threads: int):
    mdir = _rapidocr_model_dir()
    missing = [m for m in OCR_MODELS if not os.path.isfile(os.path.join(mdir, m))]
    if missing:
        raise JobError("OCR model file missing (" + ", ".join(missing) + "); models are never downloaded by the server")
    import logging
    logging.disable(logging.INFO)  # rapidocr logs every step at INFO
    from rapidocr import RapidOCR
    from rapidocr.utils.typings import ModelType, OCRVersion
    params = {"Det.ocr_version": OCRVersion.PPOCRV6, "Det.model_type": ModelType.SMALL,
              "Rec.ocr_version": OCRVersion.PPOCRV6, "Rec.model_type": ModelType.SMALL,
              "Global.log_level": "warning"}
    if threads and threads > 0:
        params["EngineConfig.onnxruntime.intra_op_num_threads"] = int(threads)
    try:
        eng = RapidOCR(params=params)
    except Exception:
        params.pop("Global.log_level", None)
        params.pop("EngineConfig.onnxruntime.intra_op_num_threads", None)
        eng = RapidOCR(params=params)

    def run(img):
        r = eng(img)
        if r.boxes is None:
            return []
        return [{"box": [[float(x), float(y)] for x, y in b.tolist()], "text": str(t), "score": round(float(s), 3)}
                for b, t, s in zip(r.boxes, r.txts, r.scores)]
    return run


def _read_bgr(path: str):
    import cv2
    import numpy as np
    data = np.fromfile(path, dtype=np.uint8)    # cv2.imread fails on some Windows paths
    img = cv2.imdecode(data, cv2.IMREAD_COLOR)
    if img is None:
        raise JobError(f"the {os.path.basename(path).split('.')[0]} photo could not be decoded")
    return img


def job_ocr(job: dict) -> dict:
    photos = job.get("photos") or {}
    if not photos:
        raise JobError("no label photo to read")
    t0 = time.perf_counter()
    run = make_ocr(int(job.get("threads") or 0))
    load_s = time.perf_counter() - t0
    out = {}
    for role, path in photos.items():
        img = _read_bgr(path)
        t1 = time.perf_counter()
        items = run(img)
        out[role] = {"items": items, "seconds": round(time.perf_counter() - t1, 2),
                     "size": [int(img.shape[1]), int(img.shape[0])]}
    return {"ok": True, "engine": {"name": "rapidocr", "version": _version("rapidocr"), "model": "PP-OCRv6 small",
                                   "runtime": "onnxruntime " + str(_version("onnxruntime")),
                                   "preprocessing": "none (raw photo)"},
            "load_s": round(load_s, 2), "photos": out, "peak_mb": _peak_mb()}


# --------------------------------------------------------------------- cut-out
def _u2net_path(model_home: str) -> str:
    return os.path.join(model_home, "models", "u2net", "u2net.onnx")


def background(size: int):
    """Soft neutral studio sweep: warm light grey, lighter in the middle."""
    import numpy as np
    from PIL import Image
    w = h = size
    y = np.linspace(0, 1, h)[:, None]
    x = np.linspace(-1, 1, w)[None, :]
    top = np.array([246, 245, 243], float)
    bot = np.array([226, 223, 219], float)
    base = top * (1 - y[..., None]) + bot * y[..., None]
    r = np.sqrt(x ** 2 + ((y - 0.45) * 1.6) ** 2)
    light = np.clip(1 - r, 0, 1)[..., None] * 10
    img = np.clip(base + light, 0, 255).astype(np.uint8)
    return Image.fromarray(np.broadcast_to(img, (h, w, 3)).copy(), "RGB")


def clean_alpha(a):
    """Keep the main blob (+ anything >= 15 % of it, e.g. a separate cap); soften the edge by about 1 px."""
    import numpy as np
    from PIL import Image, ImageFilter
    from scipy import ndimage
    arr = np.asarray(a, dtype=np.uint8)
    hard = arr > 127
    lab, n = ndimage.label(hard)
    if n > 1:
        sizes = ndimage.sum(hard, lab, range(1, n + 1))
        big = [i + 1 for i, s in enumerate(sizes) if s >= 0.15 * sizes.max()]
        mask = ndimage.binary_dilation(np.isin(lab, big), iterations=3)
        arr = np.where(mask, arr, 0).astype(np.uint8)
    return Image.fromarray(arr, "L").filter(ImageFilter.GaussianBlur(0.8))


def composite(rgb, alpha):
    """The F1.0 'recomposite' look: glow, contact (or drop) shadow, product with a gentle highlight bloom."""
    import numpy as np
    from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps
    bbox = alpha.point(lambda v: 255 if v > 25 else 0).getbbox()
    if bbox is None:
        return None
    subj, a = rgb.crop(bbox), alpha.crop(bbox)
    sw, sh = subj.size
    scale = min(CANVAS * 0.80 / sh, CANVAS * 0.78 / sw)
    nw, nh = max(1, int(sw * scale)), max(1, int(sh * scale))
    subj = subj.resize((nw, nh), Image.LANCZOS)
    a = a.resize((nw, nh), Image.LANCZOS)
    ox = (CANVAS - nw) // 2
    flat = sw > 1.2 * sh   # a pack lying flat: centred, drop shadow under the whole silhouette
    floor_y = int(CANVAS * 0.90) if not flat else (CANVAS + nh) // 2 + int(CANVAS * 0.04)
    oy = floor_y - nh
    canvas = background(CANVAS).convert("RGBA")
    glow = Image.new("L", (CANVAS, CANVAS), 0)
    glow.paste(a, (ox, oy))
    glow = glow.filter(ImageFilter.GaussianBlur(CANVAS * 0.035)).point(lambda v: int(v * 0.55))
    canvas = Image.composite(Image.new("RGBA", canvas.size, (255, 255, 255, 255)), canvas, glow)
    bottom = np.asarray(a)[-max(3, nh // 40):, :]
    cols = np.where(bottom.max(axis=0) > 60)[0]
    bx0, bx1 = (float(ox + cols.min()), float(ox + cols.max())) if len(cols) else (ox + nw * 0.2, ox + nw * 0.8)
    bw = bx1 - bx0
    soft = Image.new("L", (CANVAS, CANVAS), 0)
    ImageDraw.Draw(soft).ellipse([bx0 - bw * 0.15, floor_y - bw * 0.06, bx1 + bw * 0.15, floor_y + bw * 0.08], fill=150)
    soft = soft.filter(ImageFilter.GaussianBlur(max(4, bw * 0.10)))
    tight = Image.new("L", (CANVAS, CANVAS), 0)
    ImageDraw.Draw(tight).ellipse([bx0 + bw * 0.03, floor_y - bw * 0.025, bx1 - bw * 0.03, floor_y + bw * 0.03], fill=190)
    tight = tight.filter(ImageFilter.GaussianBlur(max(2, bw * 0.03)))
    shadow = ImageChops.lighter(soft, tight)
    if flat:
        drop = Image.new("L", (CANVAS, CANVAS), 0)
        drop.paste(a, (ox + int(nw * 0.01), oy + int(nh * 0.06)))
        shadow = drop.filter(ImageFilter.GaussianBlur(CANVAS * 0.018)).point(lambda v: int(v * 0.45))
    canvas = Image.composite(Image.new("RGBA", canvas.size, (70, 62, 55, 255)), canvas, shadow)
    s = subj.convert("RGB")
    hi = ImageOps.grayscale(s).point(lambda v: 0 if v < 215 else int((v - 215) * 255 / 40))
    bloom = Image.composite(s, Image.new("RGB", s.size, 0), hi).filter(ImageFilter.GaussianBlur(6))
    s = ImageChops.add(s, bloom.point(lambda v: int(v * 0.20)))
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    layer.paste(s.convert("RGBA"), (ox, oy))
    lay_a = Image.new("L", canvas.size, 0)
    lay_a.paste(a, (ox, oy))
    layer.putalpha(lay_a)
    return Image.alpha_composite(canvas, layer).convert("RGB")


def job_cutout(job: dict) -> dict:
    model_home = job.get("model_home") or ""
    if not os.path.isfile(_u2net_path(model_home)):
        raise JobError("cut-out model u2net.onnx missing; models are never downloaded by the server")
    os.environ["U2NET_HOME"] = model_home
    out_dir = job["out_dir"]
    from PIL import Image, ImageOps
    try:
        orig = ImageOps.exif_transpose(Image.open(job["photo"])).convert("RGB")
    except Exception:
        raise JobError("the product photo could not be decoded")
    if max(orig.size) > CUT_MAX_SIDE:
        f = CUT_MAX_SIDE / max(orig.size)
        orig = orig.resize((max(1, int(orig.width * f)), max(1, int(orig.height * f))), Image.LANCZOS)
    t0 = time.perf_counter()
    from rembg import new_session, remove
    sess = new_session("u2net")
    load_s = time.perf_counter() - t0
    t1 = time.perf_counter()
    mask = remove(orig, session=sess, only_mask=True, post_process_mask=True)
    mask_s = time.perf_counter() - t1
    alpha = clean_alpha(mask.convert("L"))
    comp = composite(orig, alpha)
    if comp is None:
        raise JobError("no product was found in the photo (empty mask); retake it on a plain surface")
    cut = orig.copy()
    cut.putalpha(alpha)
    cut.save(os.path.join(out_dir, "cutout.webp"), "WEBP", quality=90)
    comp.save(os.path.join(out_dir, "clean.webp"), "WEBP", quality=88)
    return {"ok": True, "engine": {"name": "rembg", "version": _version("rembg"), "model": "u2net",
                                   "composite": "soft sweep + contact/drop shadow + gentle bloom"},
            "load_s": round(load_s, 2), "seconds": round(mask_s, 2), "files": ["cutout.webp", "clean.webp"],
            "peak_mb": _peak_mb()}


def job_probe(job: dict) -> dict:
    try:
        mdir = _rapidocr_model_dir()
        ocr_models = all(os.path.isfile(os.path.join(mdir, m)) for m in OCR_MODELS)
    except JobError:
        ocr_models = False
    return {"ok": True, "python": sys.version.split()[0], "rapidocr": _version("rapidocr"),
            "onnxruntime": _version("onnxruntime"), "rembg": _version("rembg"), "ocr_models": ocr_models,
            "u2net": os.path.isfile(_u2net_path(job.get("model_home") or ""))}


JOBS = {"ocr": job_ocr, "cutout": job_cutout, "probe": job_probe}


def main(argv) -> int:
    if len(argv) != 2:
        print("usage: label_worker.py <job.json>", file=sys.stderr)
        return 64
    with open(argv[1], encoding="utf-8") as fh:
        job = json.load(fh)
    result_path = job["result_path"]
    fn = JOBS.get(job.get("kind"))
    if fn is None:
        _write_result(result_path, {"ok": False, "reason": "unknown job kind"})
        return 2
    try:
        res = fn(job)
    except JobError as e:
        _write_result(result_path, {"ok": False, "reason": str(e)})
        return 2
    except MemoryError:
        _write_result(result_path, {"ok": False, "reason": "the laptop ran out of memory during the job"})
        return 2
    _write_result(result_path, res)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
