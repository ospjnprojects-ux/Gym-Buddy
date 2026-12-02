"""Makes the Google Play store graphics from the app's own launcher icon.

Run from the GymBuddy folder (needs Python with Pillow):
    python docs/play-store/assets/make_graphics.py

Writes into docs/play-store/assets/:
    icon-512.png             512 x 512, 32-bit PNG, full square (Play rounds the corners itself)
    feature-graphic-1024x500.png   1024 x 500, 24-bit PNG (no transparency, as Play requires)
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parent
ICON = ROOT / "app" / "assets" / "icon" / "gymbuddy_phone_icon.png"
FG = ROOT / "app" / "assets" / "icon" / "gymbuddy_phone_icon_fg.png"

# Brand colours sampled from the launcher icon (top-left -> bottom-right gradient).
TOP_LEFT = (91, 72, 252)
BOTTOM_RIGHT = (128, 99, 240)


def gradient(w: int, h: int) -> Image.Image:
    """Diagonal gradient like the launcher icon."""
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            t = (x / max(w - 1, 1) + y / max(h - 1, 1)) / 2
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(TOP_LEFT, BOTTOM_RIGHT))
    return img


def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    for name in (["segoeuib.ttf", "arialbd.ttf"] if bold else ["segoeui.ttf", "arial.ttf"]):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default()


def make_icon() -> None:
    icon = Image.open(ICON).convert("RGBA")
    base = gradient(icon.width, icon.height).convert("RGBA")
    # The launcher PNG has rounded transparent corners: fill them with the gradient so the
    # Play icon is a full square (Play applies its own mask).
    full = Image.alpha_composite(base, icon)
    full.resize((512, 512), Image.LANCZOS).save(OUT / "icon-512.png")


def make_feature() -> None:
    w, h = 1024, 500
    img = gradient(w, h).convert("RGBA")
    fg = Image.open(FG).convert("RGBA")
    box = fg.getbbox()  # the white dumbbell only
    bell = fg.crop(box)
    scale = 300 / bell.width
    bell = bell.resize((round(bell.width * scale), round(bell.height * scale)), Image.LANCZOS)
    img.alpha_composite(bell, (70, (h - bell.height) // 2))
    d = ImageDraw.Draw(img)
    d.text((420, 150), "Gym Buddy", font=font(92, bold=True), fill="white")
    d.text((424, 270), "Workouts, food and streaks", font=font(40), fill="white")
    d.text((424, 322), "Works offline. Your data stays yours.", font=font(32), fill=(235, 232, 255))
    img.convert("RGB").save(OUT / "feature-graphic-1024x500.png")


if __name__ == "__main__":
    make_icon()
    make_feature()
    print("written:", OUT / "icon-512.png", OUT / "feature-graphic-1024x500.png")
