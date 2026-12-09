"""Persistent scan history (~/.local/state/dux-ocr/history)."""

from __future__ import annotations

import fcntl
import json
import os
import time
import uuid
from contextlib import contextmanager
from pathlib import Path

import cv2
import numpy as np

from .paths import HISTORY_DIR

INDEX = "index.json"
PREVIEW_MAX_SIDE = 2400


@contextmanager
def _locked(d: Path):
    d.mkdir(parents=True, exist_ok=True)
    os.chmod(d, 0o700)
    with open(d / ".lock", "w") as lf:
        fcntl.flock(lf, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lf, fcntl.LOCK_UN)


def _read(d: Path) -> list[dict]:
    try:
        data = json.loads((d / INDEX).read_text(encoding="utf-8"))
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def _write(d: Path, entries: list[dict]) -> None:
    tmp = d / (INDEX + ".tmp")
    tmp.write_text(json.dumps(entries, ensure_ascii=False), encoding="utf-8")
    os.replace(tmp, d / INDEX)


def _prune(d: Path, entries: list[dict], limit: int) -> list[dict]:
    keep, drop = entries[:limit], entries[limit:]
    for e in drop:
        img = e.get("image")
        if img:
            try:
                (d / Path(img).name).unlink()
            except OSError:
                pass
    # remove orphaned images
    referenced = {Path(e["image"]).name for e in keep if e.get("image")}
    for f in [*d.glob("*.png"), *d.glob("*.webp")]:
        if f.name not in referenced:
            try:
                f.unlink()
            except OSError:
                pass
    return keep


def add(entry: dict, image: np.ndarray | None, limit: int = 30, d: Path = HISTORY_DIR) -> dict:
    """Store a scan. `entry` holds text/items/meta; `image` (BGR) is stored as a PNG preview."""
    if limit <= 0:
        return entry
    with _locked(d):
        eid = time.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:6]
        entry = dict(entry, id=eid, time=time.time())
        if image is not None:
            h, w = image.shape[:2]
            s = min(1.0, PREVIEW_MAX_SIDE / max(h, w))
            prev = cv2.resize(image, (int(w * s), int(h * s)), interpolation=cv2.INTER_AREA) if s < 1 else image
            # PNG: lossless for text and decodable by every Qt build (WebP needs qt6-imageformats)
            p = d / f"{eid}.png"
            ok = cv2.imwrite(str(p), prev, [cv2.IMWRITE_PNG_COMPRESSION, 6])
            if ok:
                os.chmod(p, 0o600)
                entry["image"] = str(p)
        entries = [entry] + [e for e in _read(d) if e.get("id") != eid]
        _write(d, _prune(d, entries, limit))
    return entry


def list_entries(limit: int = 100, d: Path = HISTORY_DIR, full: bool = False) -> list[dict]:
    entries = _read(d)[:limit]
    if full:
        return entries
    out = []
    for e in entries:
        t = e.get("text", "")
        out.append(
            {
                "id": e.get("id"),
                "time": e.get("time"),
                "source": e.get("source"),
                "preview": t[:160],
                "chars": len(t),
                "lines": e.get("line_count", t.count("\n") + 1 if t else 0),
                "image": e.get("image", ""),
            }
        )
    return out


def get(eid: str, d: Path = HISTORY_DIR) -> dict | None:
    return next((e for e in _read(d) if e.get("id") == eid), None)


def delete(eid: str, d: Path = HISTORY_DIR) -> bool:
    with _locked(d):
        entries = _read(d)
        new = [e for e in entries if e.get("id") != eid]
        if len(new) == len(entries):
            return False
        _write(d, _prune(d, new, len(new)))
        return True


def update_text(eid: str, text: str, d: Path = HISTORY_DIR) -> bool:
    with _locked(d):
        entries = _read(d)
        for e in entries:
            if e.get("id") == eid:
                e["text"] = text
                e["edited"] = True
                _write(d, entries)
                return True
    return False


def clear(d: Path = HISTORY_DIR) -> int:
    with _locked(d):
        n = len(_read(d))
        _write(d, _prune(d, [], 0))
        return n
