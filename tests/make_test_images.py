#!/usr/bin/env python3
"""Generate synthetic OCR test images with known ground truth.

Usage: make_test_images.py OUTDIR

Writes <name>.png and <name>.txt (ground truth) pairs covering situations a
desktop OCR tool meets in practice: dark-theme UI text, tiny HiDPI-less text,
code, multi-column layout, multilingual text (Vietnamese, Chinese, Japanese,
German, Russian), rotated text and a low-contrast/noisy capture.
"""

import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

FONT_DIR = Path("/usr/share/fonts")
SANS = FONT_DIR / "noto/NotoSans-Regular.ttf"
SERIF = FONT_DIR / "noto/NotoSerif-Regular.ttf"
MONO = FONT_DIR / "noto/NotoSansMono-Regular.ttf"
CJK = FONT_DIR / "noto-cjk/NotoSansCJK-Regular.ttc"


def font(path: Path, size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(str(path), size, index=index)


def render(lines, fnt, fg, bg, pad=24, spacing=10, width=None):
    dummy = ImageDraw.Draw(Image.new("RGB", (10, 10)))
    widths = [dummy.textbbox((0, 0), l, font=fnt)[2] for l in lines]
    lh = fnt.size + spacing
    w = width or (max(widths) + 2 * pad)
    h = len(lines) * lh + 2 * pad
    img = Image.new("RGB", (w, h), bg)
    d = ImageDraw.Draw(img)
    for i, l in enumerate(lines):
        d.text((pad, pad + i * lh), l, font=fnt, fill=fg)
    return img


def save(out: Path, name: str, img: Image.Image, truth: str):
    img.save(out / f"{name}.png")
    (out / f"{name}.txt").write_text(truth, encoding="utf-8")


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    random.seed(7)

    lines = [
        "The quick brown fox jumps over the lazy dog.",
        "Invoice #2026-1182 total: $1,249.50 (due 12/31)",
        "Contact: support@example.org or +1 (555) 010-7788",
    ]
    save(out, "01_light_paragraph", render(lines, font(SANS, 28), (20, 20, 20), (255, 255, 255)), "\n".join(lines))

    ui = ["Settings", "Wi-Fi  Connected", "Bluetooth  Off", "Battery 87%  ·  3 h 12 min left"]
    save(out, "02_dark_ui", render(ui, font(SANS, 18), (225, 225, 235), (32, 33, 40)), "\n".join(ui))

    small = ["Terms apply. Offer valid until January 15, 2027 while supplies last.", "Model DX-4400 / Serial 8F3K-22QZ-0091"]
    save(out, "03_small_text", render(small, font(SANS, 12), (60, 60, 60), (250, 250, 250), pad=8, spacing=4), "\n".join(small))

    code = [
        "def fib(n: int) -> int:",
        "    if n < 2:",
        "        return n",
        "    return fib(n - 1) + fib(n - 2)  # O(2^n)",
    ]
    save(out, "04_code", render(code, font(MONO, 20), (200, 220, 255), (24, 26, 33)), "\n".join(code))

    vi = ["Tiếng Việt có dấu: Hà Nội, Đà Nẵng, Thành phố Hồ Chí Minh.", "Xin chào, bạn khỏe không?"]
    save(out, "05_vietnamese", render(vi, font(SANS, 26), (0, 0, 0), (255, 255, 255)), "\n".join(vi))

    zh = ["光学字符识别是一项重要的技术。", "今天天气很好，我们去公园散步吧。"]
    save(out, "06_chinese", render(zh, font(CJK, 30), (0, 0, 0), (255, 255, 255)), "\n".join(zh))

    ja = ["日本語のテキスト認識テストです。", "東京駅まで電車で三十分かかります。"]
    save(out, "07_japanese", render(ja, font(CJK, 30), (0, 0, 0), (255, 255, 255)), "\n".join(ja))

    eu = ["Größe: Überprüfung der Straße für Fußgänger.", "Привет, как дела? Всё хорошо."]
    save(out, "08_german_russian", render(eu, font(SERIF, 26), (10, 10, 10), (255, 255, 255)), "\n".join(eu))

    # Two-column layout
    left = ["Column one starts here", "and continues below.", "Third line left."]
    right = ["Right column text", "is read separately.", "Final right line."]
    f = font(SANS, 22)
    img = Image.new("RGB", (900, 170), (255, 255, 255))
    d = ImageDraw.Draw(img)
    for i, l in enumerate(left):
        d.text((24, 24 + i * 40), l, font=f, fill=(0, 0, 0))
    for i, l in enumerate(right):
        d.text((520, 24 + i * 40), l, font=f, fill=(0, 0, 0))
    save(out, "09_two_columns", img, "\n".join(a + "    " + b for a, b in zip(left, right)))

    # Rotated (8 degrees)
    rot_lines = ["Slightly rotated receipt text", "TOTAL 42.17 EUR"]
    img = render(rot_lines, font(SANS, 30), (0, 0, 0), (255, 255, 255), pad=60)
    img = img.rotate(8, expand=True, fillcolor=(255, 255, 255), resample=Image.BICUBIC)
    save(out, "10_rotated", img, "\n".join(rot_lines))

    # Low contrast + noise + blur (photo-ish)
    noisy = ["Low contrast scan with noise", "Reference: AX-73-QP"]
    img = render(noisy, font(SANS, 26), (120, 120, 120), (170, 170, 170))
    px = img.load()
    for _ in range(img.width * img.height // 12):
        x, y = random.randrange(img.width), random.randrange(img.height)
        v = random.randint(90, 210)
        px[x, y] = (v, v, v)
    img = img.filter(ImageFilter.GaussianBlur(0.8))
    save(out, "11_noisy_low_contrast", img, "\n".join(noisy))

    # Large image (screenshot-sized) for timing
    big_lines = [f"Line {i:02d}: Lorem ipsum dolor sit amet, consectetur adipiscing elit {i * 37}." for i in range(40)]
    img = render(big_lines, font(SANS, 22), (230, 230, 230), (30, 30, 30), pad=40, spacing=14, width=2560)
    img = img.resize((2560, max(img.height, 1440)))
    save(out, "12_large_screenshot", img, "\n".join(big_lines))

    # Vertical text (stacked CJK column)
    vert = "竖排文字测试"
    f = font(CJK, 36)
    img = Image.new("RGB", (90, 60 + 44 * len(vert)), (255, 255, 255))
    d = ImageDraw.Draw(img)
    for i, ch in enumerate(vert):
        d.text((26, 30 + i * 44), ch, font=f, fill=(0, 0, 0))
    save(out, "13_vertical_cjk", img, vert)

    print(f"wrote test images to {out}")


if __name__ == "__main__":
    main()
