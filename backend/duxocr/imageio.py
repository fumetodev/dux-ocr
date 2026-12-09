"""Robust image loading: alpha flattening, odd formats, size guards."""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from pathlib import Path

import cv2
import numpy as np

MAX_PIXELS = 60_000_000  # ~ 8K x 7K; larger inputs are downscaled before OCR

SVG_EXT = {".svg", ".svgz"}


class ImageError(Exception):
    pass


def _flatten_alpha(img: np.ndarray) -> np.ndarray:
    """Composite a BGRA image on a background that contrasts with its content."""
    bgr = img[:, :, :3].astype(np.float32)
    a = img[:, :, 3:4].astype(np.float32) / 255.0
    opaque = a[:, :, 0] > 0.5
    if opaque.any():
        lum = float(bgr[opaque].mean())
    else:
        lum = 0.0
    # light glyphs on transparency -> dark background, otherwise white
    bg = 0.0 if lum > 160 else 255.0
    out = bgr * a + bg * (1.0 - a)
    return np.clip(out, 0, 255).astype(np.uint8)


def _from_pil(path: Path) -> np.ndarray | None:
    try:
        from PIL import Image, ImageOps
    except ImportError:
        return None
    try:
        with Image.open(path) as im:
            im = ImageOps.exif_transpose(im)
            if getattr(im, "n_frames", 1) > 1:
                im.seek(0)
            if im.mode in ("RGBA", "LA", "PA") or (im.mode == "P" and "transparency" in im.info):
                arr = np.array(im.convert("RGBA"))
                return cv2.cvtColor(arr, cv2.COLOR_RGBA2BGRA)
            arr = np.array(im.convert("RGB"))
            return cv2.cvtColor(arr, cv2.COLOR_RGB2BGR)
    except Exception:
        return None


def _rasterize_svg(path: Path) -> np.ndarray | None:
    exe = shutil.which("rsvg-convert")
    if exe:
        with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
            r = subprocess.run([exe, "-w", "2000", "-a", "-f", "png", "-o", tmp.name, str(path)], capture_output=True, timeout=30)
            if r.returncode == 0:
                return cv2.imread(tmp.name, cv2.IMREAD_UNCHANGED)
    exe = shutil.which("magick") or shutil.which("convert")
    if exe:
        with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
            r = subprocess.run([exe, "-density", "200", str(path), tmp.name], capture_output=True, timeout=30)
            if r.returncode == 0:
                return cv2.imread(tmp.name, cv2.IMREAD_UNCHANGED)
    return None


def load_image(path: str | Path) -> np.ndarray:
    """Load any common image as a 3-channel BGR uint8 array."""
    p = Path(path)
    if not p.is_file():
        raise ImageError(f"not a file: {p}")
    if p.stat().st_size == 0:
        raise ImageError("image file is empty")

    img = None
    if p.suffix.lower() in SVG_EXT:
        img = _rasterize_svg(p)
        if img is None:
            raise ImageError("cannot rasterize SVG (install librsvg or ImageMagick)")
    else:
        data = np.fromfile(str(p), dtype=np.uint8)
        img = cv2.imdecode(data, cv2.IMREAD_UNCHANGED)
        if img is None:
            img = _from_pil(p)
    if img is None:
        raise ImageError("unsupported or corrupt image")

    if img.dtype != np.uint8:  # 16-bit PNG/TIFF
        img = (img / 257).astype(np.uint8) if img.dtype == np.uint16 else cv2.convertScaleAbs(img)
    if img.ndim == 2:
        img = cv2.cvtColor(img, cv2.COLOR_GRAY2BGR)
    elif img.shape[2] == 4:
        img = _flatten_alpha(img)
    elif img.shape[2] == 2:
        img = cv2.cvtColor(img[:, :, 0], cv2.COLOR_GRAY2BGR)

    h, w = img.shape[:2]
    if h < 2 or w < 2:
        raise ImageError("image is too small")
    if h * w > MAX_PIXELS:
        s = (MAX_PIXELS / (h * w)) ** 0.5
        img = cv2.resize(img, (int(w * s), int(h * s)), interpolation=cv2.INTER_AREA)
    return np.ascontiguousarray(img)


def prepare(img: np.ndarray, upscale_small: bool = True, grayscale: bool = False) -> np.ndarray:
    """Optional pre-processing before the OCR pipeline."""
    if grayscale:
        g = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        img = cv2.cvtColor(g, cv2.COLOR_GRAY2BGR)
    if upscale_small:
        h, w = img.shape[:2]
        # A single tiny line (e.g. a selected word in a 1x-scaled UI): give the
        # recogniser more pixels per glyph.
        if h < 40:
            s = 40.0 / h
            if w * s <= 8000:
                img = cv2.resize(img, (int(round(w * s)), 40), interpolation=cv2.INTER_CUBIC)
    return img
