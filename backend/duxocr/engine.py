"""PP-OCRv6 inference on CPU with ONNX Runtime.

Pipeline
--------
1. Text detection (DB, "differentiable binarisation"): the detector produces a
   per-pixel text probability map; connected regions are turned into rotated
   rectangles and expanded ("unclipped") back to full text-line extent.
2. Each text line is cut out with a perspective warp (handles rotated text);
   tall crops (vertical text) are rotated by 90 degrees.
3. Text recognition (SVTR-style encoder + CTC head) over batches of crops of
   similar aspect ratio, decoded greedily against the 18 710-entry dictionary.

Both the models converted by tools/convert_models.py (rec outputs argmax/prob)
and PaddlePaddle's official ONNX exports (rec outputs a full softmax) are
supported.
"""

from __future__ import annotations

import json
import math
import os
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

import cv2
import numpy as np

try:
    import pyclipper
except ImportError:  # pragma: no cover - checked by `duxocr doctor`
    pyclipper = None

import onnxruntime as ort

# Detector normalisation (applied on BGR channel order, as PaddleOCR does)
DET_MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
DET_STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)
REC_HEIGHT = 48
REC_MIN_WIDTH = 320
REC_MAX_WIDTH = 3200


@dataclass
class OcrOptions:
    # detection
    det_limit_type: str = "min"  # "min": upscale until the short side >= limit, "max": cap the long side
    det_limit_side_len: int = 736
    det_max_side: int = 4000
    det_max_upscale: float = 3.0  # never enlarge the image more than this for detection
    det_thresh: float = 0.2
    box_thresh: float = 0.45
    unclip_ratio: float = 1.4
    max_candidates: int = 3000
    use_dilation: bool = False
    pad: int = 16  # border added before detection so text touching the edge is found
    # recognition
    rec_batch_size: int = 1  # measured fastest on CPU (padding costs more than batching saves)
    drop_score: float = 0.5
    try_rotate_180: bool = False  # re-read low-confidence lines upside down
    script: str = "default"  # recogniser: "default" (PP-OCRv6) or an installed script pack
    # misc
    invert: str = "auto"  # auto | never | always (only applied to recognition crops when "always")

    @classmethod
    def from_dict(cls, d: dict | None) -> "OcrOptions":
        o = cls()
        if not d:
            return o
        for k, v in d.items():
            if hasattr(o, k) and v is not None:
                cur = getattr(o, k)
                try:
                    if isinstance(cur, bool):
                        v = v if isinstance(v, bool) else str(v).lower() in ("1", "true", "yes", "on")
                    elif isinstance(cur, int):
                        v = int(v)
                    elif isinstance(cur, float):
                        v = float(v)
                    else:
                        v = str(v)
                except (TypeError, ValueError):
                    continue
                setattr(o, k, v)
        return o


@dataclass
class TextItem:
    box: np.ndarray  # (4, 2) float32, clockwise from top-left
    text: str
    score: float

    @property
    def x0(self) -> float:
        return float(self.box[:, 0].min())

    @property
    def x1(self) -> float:
        return float(self.box[:, 0].max())

    @property
    def y0(self) -> float:
        return float(self.box[:, 1].min())

    @property
    def y1(self) -> float:
        return float(self.box[:, 1].max())

    @property
    def height(self) -> float:
        # height of the rotated rectangle, not of its axis-aligned bounding box
        b = self.box
        return float(max(np.linalg.norm(b[0] - b[3]), np.linalg.norm(b[1] - b[2]), 1.0))

    @property
    def cy(self) -> float:
        return float(self.box[:, 1].mean())

    def to_dict(self) -> dict:
        return {
            "text": self.text,
            "score": round(self.score, 4),
            "box": [[round(float(x), 1), round(float(y), 1)] for x, y in self.box],
        }


@dataclass
class OcrResult:
    items: list[TextItem] = field(default_factory=list)
    width: int = 0
    height: int = 0
    timings: dict = field(default_factory=dict)
    dropped: int = 0


def default_threads() -> int:
    """Models this small stop scaling at ~4 threads (measured on an 8-core Zen 5:
    4 threads == 8 threads, 16 threads 40% slower), so leave the rest of the CPU free."""
    n = os.cpu_count() or 4
    phys = max(1, n // 2) if n >= 4 else n
    return max(1, min(phys, 4))


class OcrEngine:
    def __init__(self, model_dir: str | Path, threads: int = 0):
        self.model_dir = Path(model_dir)
        self.threads = threads if threads and threads > 0 else default_threads()
        self._lock = threading.Lock()
        self._load()

    # ------------------------------------------------------------------ setup
    def _session(self, path: Path) -> ort.InferenceSession:
        so = ort.SessionOptions()
        so.intra_op_num_threads = self.threads
        so.inter_op_num_threads = 1
        so.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
        so.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
        so.log_severity_level = 3
        # Variable input shapes: avoid the arena growing without bound
        so.enable_cpu_mem_arena = False
        return ort.InferenceSession(str(path), sess_options=so, providers=["CPUExecutionProvider"])

    def _load(self) -> None:
        md = self.model_dir
        manifest = {}
        if (md / "manifest.json").exists():
            manifest = json.loads((md / "manifest.json").read_text(encoding="utf-8"))
        self.manifest = manifest
        det_path = md / manifest.get("det", {}).get("file", "det.onnx")
        if not det_path.exists():
            raise FileNotFoundError(f"model file missing: {det_path}")
        t0 = time.perf_counter()
        self.det = self._session(det_path)
        self.det_input = self.det.get_inputs()[0].name
        self._recs: dict[str, Recognizer] = {}
        self.recognizer("default")
        self.load_ms = (time.perf_counter() - t0) * 1000

    def available_scripts(self) -> dict:
        out = {"default": {"label": "Multilingual (PP-OCRv6)", "languages": "Chinese, English, Japanese, Western European"}}
        for name, p in (self.manifest.get("packs") or {}).items():
            if (self.model_dir / p.get("file", "")).exists():
                out[name] = {"label": p.get("label", name), "languages": p.get("languages", "")}
        return out

    def recognizer(self, name: str) -> "Recognizer":
        name = name or "default"
        rec = self._recs.get(name)
        if rec is not None:
            return rec
        md = self.model_dir
        if name == "default":
            r = self.manifest.get("rec", {})
            rec_path, dict_path = md / r.get("file", "rec.onnx"), md / r.get("dict", "rec_dict.json")
        else:
            p = (self.manifest.get("packs") or {}).get(name)
            if not p:
                raise ValueError(f"script pack '{name}' is not installed")
            rec_path, dict_path = md / p["file"], md / p["dict"]
        for f in (rec_path, dict_path):
            if not f.exists():
                raise FileNotFoundError(f"model file missing: {f}")
        rec = Recognizer(self._session(rec_path), json.loads(dict_path.read_text(encoding="utf-8")))
        self._recs[name] = rec
        return rec

    def info(self) -> dict:
        return {
            "model_dir": str(self.model_dir),
            "family": self.manifest.get("family", "PP-OCRv6"),
            "tier": self.manifest.get("tier", "small"),
            "threads": self.threads,
            "scripts": self.available_scripts(),
            "loaded_scripts": sorted(self._recs),
            "load_ms": round(self.load_ms, 1),
            "onnxruntime": ort.__version__,
        }

    def warmup(self) -> None:
        img = np.full((64, 256, 3), 255, np.uint8)
        cv2.putText(img, "warmup", (10, 45), cv2.FONT_HERSHEY_SIMPLEX, 1.2, (0, 0, 0), 2)
        self.run(img, OcrOptions())

    # -------------------------------------------------------------- detection
    def _det_resize(self, img: np.ndarray, o: OcrOptions):
        h, w = img.shape[:2]
        limit = max(32, int(o.det_limit_side_len))
        if o.det_limit_type == "max":
            ratio = limit / max(h, w) if max(h, w) > limit else 1.0
        else:
            ratio = limit / min(h, w) if min(h, w) < limit else 1.0
            ratio = min(ratio, max(1.0, o.det_max_upscale))
        rh, rw = h * ratio, w * ratio
        if max(rh, rw) > o.det_max_side:
            r2 = o.det_max_side / max(rh, rw)
            rh, rw = rh * r2, rw * r2
        rh = max(int(round(rh / 32) * 32), 32)
        rw = max(int(round(rw / 32) * 32), 32)
        interp = cv2.INTER_LINEAR if ratio <= 1.0 else cv2.INTER_CUBIC
        resized = cv2.resize(img, (rw, rh), interpolation=interp)
        return resized, rh / h, rw / w

    def detect(self, img: np.ndarray, o: OcrOptions) -> list[np.ndarray]:
        src_h, src_w = img.shape[:2]
        resized, ry, rx = self._det_resize(img, o)
        x = resized.astype(np.float32) * (1.0 / 255.0)
        x -= DET_MEAN
        x /= DET_STD
        x = np.ascontiguousarray(x.transpose(2, 0, 1)[None])
        pred = self.det.run(None, {self.det_input: x})[0][0, 0]
        return self._db_postprocess(pred, src_w, src_h, o)

    def _db_postprocess(self, pred: np.ndarray, dest_w: int, dest_h: int, o: OcrOptions) -> list[np.ndarray]:
        bitmap = (pred > o.det_thresh).astype(np.uint8)
        if o.use_dilation:
            bitmap = cv2.dilate(bitmap, np.ones((2, 2), np.uint8))
        h, w = bitmap.shape
        contours, _ = cv2.findContours(bitmap * 255, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
        boxes = []
        min_size = 3
        for contour in contours[: o.max_candidates]:
            points, sside = _mini_box(contour)
            if sside < min_size:
                continue
            score = _box_score_fast(pred, points)
            if score < o.box_thresh:
                continue
            expanded = _unclip(points, o.unclip_ratio)
            if expanded is None or len(expanded) < 4:
                continue
            box, sside = _mini_box(expanded.reshape(-1, 1, 2).astype(np.float32))
            if sside < min_size + 2:
                continue
            box[:, 0] = np.clip(np.round(box[:, 0] / w * dest_w), 0, dest_w)
            box[:, 1] = np.clip(np.round(box[:, 1] / h * dest_h), 0, dest_h)
            box = _order_clockwise(box.astype(np.float32))
            bw = int(np.linalg.norm(box[0] - box[1]))
            bh = int(np.linalg.norm(box[0] - box[3]))
            if bw <= 3 or bh <= 3:
                continue
            boxes.append(box)
        return _sort_boxes(boxes)

    # ------------------------------------------------------------ recognition
    def scripts(self, o: OcrOptions) -> list[str]:
        names = [n.strip() for n in str(o.script or "default").replace("+", ",").split(",") if n.strip()]
        return names or ["default"]

    def recognize(self, crops: list[np.ndarray], o: OcrOptions, script: str | None = None) -> list[tuple[str, float]]:
        if not crops:
            return []
        rec = self.recognizer(script or self.scripts(o)[0])
        ratios = [c.shape[1] / max(1, c.shape[0]) for c in crops]
        order = np.argsort(ratios)
        results: list[tuple[str, float]] = [("", 0.0)] * len(crops)
        bs = max(1, int(o.rec_batch_size))
        # Batch only crops of near-identical width: padding is expensive for the
        # recogniser's attention layers, so mixed-width batches are slower than
        # running lines one by one (measured: bs=8 mixed 1.7 s vs bs=1 1.0 s on a
        # full-screen capture with 104 lines).
        batch: list[int] = []
        for k in order:
            if batch and (len(batch) >= bs or ratios[k] > ratios[batch[0]] * 1.12 + 0.5):
                for j, r in zip(batch, rec.run([crops[i] for i in batch])):
                    results[j] = r
                batch = []
            batch.append(k)
        if batch:
            for j, r in zip(batch, rec.run([crops[i] for i in batch])):
                results[j] = r
        return results

    # ---------------------------------------------------------------- pipeline
    def run(self, img: np.ndarray, o: OcrOptions | None = None) -> OcrResult:
        o = o or OcrOptions()
        with self._lock:
            return self._run(img, o)

    def _run(self, img: np.ndarray, o: OcrOptions) -> OcrResult:
        t0 = time.perf_counter()
        h, w = img.shape[:2]
        pad = max(0, int(o.pad))
        work = _pad_image(img, pad) if pad else img

        boxes = self.detect(work, o)
        t1 = time.perf_counter()

        crops = [_rotate_crop(work, b) for b in boxes]
        if o.invert == "always":
            crops = [255 - c for c in crops]
        scripts = self.scripts(o)
        recs = self.recognize(crops, o, scripts[0])

        # Per-line fallback to additional script packs for lines the primary
        # recogniser clearly could not read (low confidence or far too few
        # characters for the line's length).
        if len(scripts) > 1:
            def quality(r, crop):
                text, score = r
                aspect = crop.shape[1] / max(1, crop.shape[0])
                n = len(text.replace(" ", ""))
                return score * min(1.0, n / max(0.6 * aspect, 1.0))

            for alt in scripts[1:]:
                weak = [i for i, r in enumerate(recs) if quality(r, crops[i]) < 0.8]
                if not weak:
                    break
                for i, r in zip(weak, self.recognize([crops[i] for i in weak], o, alt)):
                    if quality(r, crops[i]) > quality(recs[i], crops[i]) + 0.05:
                        recs[i] = r

        if o.try_rotate_180:
            weak = [i for i, (_, s) in enumerate(recs) if s < 0.75 and crops[i].size]
            if weak:
                flipped = self.recognize([cv2.rotate(crops[i], cv2.ROTATE_180) for i in weak], o, scripts[0])
                for i, r in zip(weak, flipped):
                    if r[1] > recs[i][1] + 0.05:
                        recs[i] = r
        t2 = time.perf_counter()

        items, dropped = [], 0
        for b, (text, score) in zip(boxes, recs):
            text = text.strip()
            if not text or score < o.drop_score:
                dropped += 1
                continue
            if pad:
                b = b - pad
                b[:, 0] = np.clip(b[:, 0], 0, w)
                b[:, 1] = np.clip(b[:, 1], 0, h)
            items.append(TextItem(box=b, text=text, score=score))
        return OcrResult(
            items=items,
            width=w,
            height=h,
            dropped=dropped,
            timings={
                "det_ms": round((t1 - t0) * 1000, 1),
                "rec_ms": round((t2 - t1) * 1000, 1),
                "total_ms": round((t2 - t0) * 1000, 1),
                "boxes": len(boxes),
            },
        )


class Recognizer:
    """One CTC text recogniser (ONNX session + dictionary)."""

    def __init__(self, session: ort.InferenceSession, chars: list[str]):
        self.session = session
        self.chars = chars
        self.input = session.get_inputs()[0].name
        self.argmax_outputs = len(session.get_outputs()) >= 2

    def run(self, crops: list[np.ndarray]) -> list[tuple[str, float]]:
        max_ratio = max(REC_MIN_WIDTH / REC_HEIGHT, max(c.shape[1] / max(1, c.shape[0]) for c in crops))
        width = min(REC_MAX_WIDTH, int(math.ceil(REC_HEIGHT * max_ratio)))
        batch = np.zeros((len(crops), 3, REC_HEIGHT, width), dtype=np.float32)
        for i, c in enumerate(crops):
            ratio = c.shape[1] / max(1, c.shape[0])
            rw = min(width, max(1, int(math.ceil(REC_HEIGHT * ratio))))
            r = cv2.resize(c, (rw, REC_HEIGHT), interpolation=cv2.INTER_LINEAR).astype(np.float32)
            r = (r * (1.0 / 255.0) - 0.5) / 0.5
            batch[i, :, :, :rw] = r.transpose(2, 0, 1)
        outs = self.session.run(None, {self.input: batch})
        if self.argmax_outputs:
            idx, prob = outs[0], outs[1]
        else:  # official PaddlePaddle export: full softmax
            idx, prob = outs[0].argmax(-1), outs[0].max(-1)
        return [self._ctc_decode(idx[i], prob[i]) for i in range(len(crops))]

    def _ctc_decode(self, idx: np.ndarray, prob: np.ndarray) -> tuple[str, float]:
        idx = idx.astype(np.int64)
        keep = np.ones(len(idx), dtype=bool)
        keep[1:] = idx[1:] != idx[:-1]
        keep &= idx != 0
        sel = idx[keep]
        if sel.size == 0:
            return "", 0.0
        chars = self.chars
        n = len(chars)
        text = "".join(chars[i] for i in sel if 0 < i < n)
        return text, float(prob[keep].mean())


# ---------------------------------------------------------------------------
# geometry helpers (ported from PaddleOCR's DBPostProcess, without shapely)


def _mini_box(contour) -> tuple[np.ndarray, float]:
    rect = cv2.minAreaRect(contour)
    pts = sorted(cv2.boxPoints(rect).tolist(), key=lambda p: p[0])
    if pts[1][1] > pts[0][1]:
        i1, i4 = 0, 1
    else:
        i1, i4 = 1, 0
    if pts[3][1] > pts[2][1]:
        i2, i3 = 2, 3
    else:
        i2, i3 = 3, 2
    box = np.array([pts[i1], pts[i2], pts[i3], pts[i4]], dtype=np.float32)
    return box, min(rect[1])


def _box_score_fast(bitmap: np.ndarray, box: np.ndarray) -> float:
    h, w = bitmap.shape[:2]
    b = box.copy()
    xmin = int(np.clip(np.floor(b[:, 0].min()), 0, w - 1))
    xmax = int(np.clip(np.ceil(b[:, 0].max()), 0, w - 1))
    ymin = int(np.clip(np.floor(b[:, 1].min()), 0, h - 1))
    ymax = int(np.clip(np.ceil(b[:, 1].max()), 0, h - 1))
    mask = np.zeros((ymax - ymin + 1, xmax - xmin + 1), dtype=np.uint8)
    b[:, 0] -= xmin
    b[:, 1] -= ymin
    cv2.fillPoly(mask, b.reshape(1, -1, 2).astype(np.int32), 1)
    return float(cv2.mean(bitmap[ymin : ymax + 1, xmin : xmax + 1], mask)[0])


def _unclip(box: np.ndarray, ratio: float):
    area = cv2.contourArea(box)
    length = cv2.arcLength(box.reshape(-1, 1, 2), True)
    if length <= 0:
        return None
    distance = area * ratio / length
    if pyclipper is None:
        # Fallback: scale the rectangle outwards from its centre
        c = box.mean(axis=0)
        r = cv2.minAreaRect(box)
        (cw, ch) = r[1]
        sx = (cw + 2 * distance) / max(cw, 1e-3)
        sy = (ch + 2 * distance) / max(ch, 1e-3)
        bp = cv2.boxPoints(((float(c[0]), float(c[1])), (cw * sx, ch * sy), r[2]))
        return bp.astype(np.float32)
    off = pyclipper.PyclipperOffset()
    off.AddPath([tuple(map(float, p)) for p in box], pyclipper.JT_ROUND, pyclipper.ET_CLOSEDPOLYGON)
    out = off.Execute(distance)
    if not out:
        return None
    # keep the largest polygon if several come back
    out = max(out, key=lambda p: abs(cv2.contourArea(np.array(p, dtype=np.float32))))
    return np.array(out, dtype=np.float32)


def _order_clockwise(pts: np.ndarray) -> np.ndarray:
    rect = np.zeros((4, 2), dtype=np.float32)
    s = pts.sum(axis=1)
    rect[0] = pts[np.argmin(s)]
    rect[2] = pts[np.argmax(s)]
    tmp = np.delete(pts, (np.argmin(s), np.argmax(s)), axis=0)
    diff = np.diff(np.array(tmp), axis=1)
    rect[1] = tmp[np.argmin(diff)]
    rect[3] = tmp[np.argmax(diff)]
    return rect


def _sort_boxes(boxes: list[np.ndarray]) -> list[np.ndarray]:
    boxes = sorted(boxes, key=lambda b: (b[0][1], b[0][0]))
    n = len(boxes)
    for i in range(n - 1):
        for j in range(i, -1, -1):
            if abs(boxes[j + 1][0][1] - boxes[j][0][1]) < 10 and boxes[j + 1][0][0] < boxes[j][0][0]:
                boxes[j], boxes[j + 1] = boxes[j + 1], boxes[j]
            else:
                break
    return boxes


def _rotate_crop(img: np.ndarray, pts: np.ndarray) -> np.ndarray:
    pts = pts.astype(np.float32)
    cw = int(max(np.linalg.norm(pts[0] - pts[1]), np.linalg.norm(pts[2] - pts[3])))
    ch = int(max(np.linalg.norm(pts[0] - pts[3]), np.linalg.norm(pts[1] - pts[2])))
    cw, ch = max(cw, 1), max(ch, 1)
    dst = np.array([[0, 0], [cw, 0], [cw, ch], [0, ch]], dtype=np.float32)
    m = cv2.getPerspectiveTransform(pts, dst)
    crop = cv2.warpPerspective(img, m, (cw, ch), borderMode=cv2.BORDER_REPLICATE, flags=cv2.INTER_CUBIC)
    if ch / cw >= 1.5:
        crop = np.rot90(crop)
    return np.ascontiguousarray(crop)


def _pad_image(img: np.ndarray, pad: int) -> np.ndarray:
    """Pad with the dominant border colour so edge-touching text is still detected."""
    border = np.concatenate([img[0], img[-1], img[:, 0], img[:, -1]], axis=0)
    color = np.median(border, axis=0).astype(np.uint8).tolist()
    return cv2.copyMakeBorder(img, pad, pad, pad, pad, cv2.BORDER_CONSTANT, value=color)
