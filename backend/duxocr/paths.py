"""Filesystem locations (XDG compliant)."""

from __future__ import annotations

import os
from pathlib import Path


def _xdg(var: str, default: str) -> Path:
    val = os.environ.get(var)
    return Path(val) if val and os.path.isabs(val) else Path.home() / default


DATA_DIR = _xdg("XDG_DATA_HOME", ".local/share") / "dux-ocr"
STATE_DIR = _xdg("XDG_STATE_HOME", ".local/state") / "dux-ocr"
MODELS_DIR = Path(os.environ.get("DUXOCR_MODELS", DATA_DIR / "models"))
HISTORY_DIR = STATE_DIR / "history"


def runtime_dir() -> Path:
    base = os.environ.get("XDG_RUNTIME_DIR")
    if base and os.path.isdir(base):
        d = Path(base) / "dux-ocr"
    else:  # pragma: no cover - unusual systems
        d = Path("/tmp") / f"dux-ocr-{os.getuid()}"
    d.mkdir(mode=0o700, parents=True, exist_ok=True)
    return d


def socket_path() -> Path:
    return runtime_dir() / "server.sock"
