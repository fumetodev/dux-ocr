"""Request -> OCR -> structured result. Shared by the server and in-process mode."""

from __future__ import annotations

import statistics
import time
from pathlib import Path

import cv2

from . import history
from .engine import OcrEngine, OcrOptions
from .imageio import load_image, prepare
from .layout import build_text
from .paths import runtime_dir

MODES = ("lines", "paragraphs", "layout", "single")
QT_SAFE_EXT = {".png", ".jpg", ".jpeg", ".bmp", ".gif", ".svg"}


class Pipeline:
    def __init__(self, model_dir: Path, threads: int = 0):
        self.engine = OcrEngine(model_dir, threads=threads)

    def process(self, req: dict) -> dict:
        t0 = time.perf_counter()
        src = Path(req["image"])
        img = load_image(src)
        h0, w0 = img.shape[:2]
        work = prepare(img, upscale_small=bool(req.get("upscale", True)), grayscale=bool(req.get("grayscale", False)))
        scale = w0 / work.shape[1]
        t_load = time.perf_counter()

        opts = OcrOptions.from_dict(req.get("options"))
        res = self.engine.run(work, opts)
        if scale != 1.0:
            for it in res.items:
                it.box = it.box * scale

        mode = req.get("mode", "lines")
        if mode not in MODES:
            mode = "lines"
        text = build_text(res.items, mode=mode, columns=bool(req.get("columns", False)))

        out = {
            "ok": True,
            "text": text,
            "items": [i.to_dict() for i in res.items],
            "width": w0,
            "height": h0,
            "mode": mode,
            "script": opts.script,
            "source": req.get("source", "file"),
            "dropped": res.dropped,
            "mean_score": round(statistics.fmean(i.score for i in res.items), 4) if res.items else 0.0,
            "line_count": text.count("\n") + 1 if text else 0,
            "timings": dict(res.timings, load_ms=round((t_load - t0) * 1000, 1)),
            "image": str(src),
        }

        limit = int(req.get("history", 0) or 0)
        if limit > 0 and text:
            entry = {k: out[k] for k in ("text", "items", "width", "height", "mode", "script", "source", "mean_score", "line_count")}
            entry = history.add(entry, img if req.get("history_images", True) else None, limit=limit)
            out["history_id"] = entry["id"]
            if entry.get("image"):
                out["image"] = entry["image"]
        elif req.get("keep_image", True):
            # Stable preview for the UI. Qt (without qt6-imageformats) only decodes a
            # few formats, and runtime inputs get cleaned up, so write a PNG copy then.
            if src.suffix.lower() not in QT_SAFE_EXT or src.is_relative_to(runtime_dir()):
                last = runtime_dir() / "last.png"
                cv2.imwrite(str(last), img, [cv2.IMWRITE_PNG_COMPRESSION, 3])
                out["image"] = str(last)
        out["timings"]["total_ms"] = round((time.perf_counter() - t0) * 1000, 1)
        return out
