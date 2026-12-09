"""duxocr command line interface.

Examples
    duxocr scan --source region --copy --notify         # select a region, OCR it, copy text
    duxocr scan --source clipboard --format text
    duxocr scan ~/Pictures/receipt.jpg --mode paragraphs
    duxocr status                                       # JSON health report
    duxocr history list
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

from . import PROTOCOL, __version__
from .paths import DATA_DIR, MODELS_DIR, STATE_DIR, runtime_dir, socket_path

EXIT_OK, EXIT_ERR, EXIT_CANCEL, EXIT_SETUP = 0, 1, 2, 3
BACKEND_DIR = Path(__file__).resolve().parent.parent

DET_PRESETS = {
    # cap the long side: quickest, may miss very small text in large images
    "fast": {"det_limit_type": "max", "det_limit_side_len": 1280},
    # PaddleOCR's default (short side >= 736) but never enlarge more than 2.5x
    "balanced": {"det_limit_type": "min", "det_limit_side_len": 736, "det_max_upscale": 2.5},
    # PaddleOCR-like unrestricted upscaling: best for tiny text, slowest
    "accurate": {"det_limit_type": "min", "det_limit_side_len": 960, "det_max_upscale": 100, "det_max_side": 4800},
}


# ------------------------------------------------------------------ client
def _request(obj: dict, timeout: float = 120.0) -> dict | None:
    path = socket_path()
    if not path.exists():
        return None
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            s.connect(str(path))
            s.sendall((json.dumps(obj) + "\n").encode())
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = s.recv(1 << 16)
                if not chunk:
                    break
                buf += chunk
        return json.loads(buf) if buf else None
    except (OSError, ValueError):
        return None


def _spawn_server(idle: float, threads: int) -> bool:
    log = runtime_dir() / "server.log"
    env = dict(os.environ)
    env["PYTHONPATH"] = str(BACKEND_DIR) + (os.pathsep + env["PYTHONPATH"] if env.get("PYTHONPATH") else "")
    with open(log, "ab") as lf:
        subprocess.Popen(
            [sys.executable, "-m", "duxocr", "serve", "--idle", str(idle), "--threads", str(threads)],
            cwd=str(BACKEND_DIR),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=lf,
            stderr=lf,
            start_new_session=True,
        )
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        r = _request({"cmd": "ping"}, timeout=2)
        if r and r.get("ok"):
            return True
        time.sleep(0.1)
    return False


def _ocr(req: dict, use_daemon: bool, idle: float, threads: int) -> dict:
    req = dict(req, cmd="ocr", idle=idle, threads=threads)
    if use_daemon:
        r = _request(req, timeout=300)
        if r is None and _spawn_server(idle, threads):
            r = _request(req, timeout=300)
        if r is not None:
            return r
    # in-process fallback / no-daemon mode
    from .pipeline import Pipeline

    return Pipeline(MODELS_DIR, threads=threads).process(req)


def _emit(obj: dict, fmt: str) -> None:
    if fmt == "json":
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    elif obj.get("ok"):
        sys.stdout.write(obj.get("text", "") + ("\n" if obj.get("text") else ""))
    else:
        sys.stderr.write(f"duxocr: {obj.get('error')}\n")
    sys.stdout.flush()


# ---------------------------------------------------------------- commands
def cmd_scan(a) -> int:
    from .capture import Cancelled, CaptureError, capture_screen, clipboard_image, copy_text, notify, resolve_input

    if not (MODELS_DIR / "det.onnx").exists():
        _emit({"ok": False, "error": "OCR models are not installed. Run the installer from the plugin settings.", "code": "not_installed"}, a.format)
        return EXIT_SETUP

    src = a.source or ("file" if a.input else "region")
    try:
        if src in ("region", "full", "window", "all", "last"):
            path = capture_screen(src, no_confirm=a.no_confirm, delay=a.delay)
        elif src in ("clipboard", "primary"):
            path = clipboard_image(primary=src == "primary")
        elif src == "stdin":
            from .capture import _tmp

            path = _tmp(".img")
            path.write_bytes(sys.stdin.buffer.read())
        else:
            if not a.input:
                raise CaptureError("no input file given")
            path = resolve_input(a.input)
    except Cancelled:
        _emit({"ok": False, "cancelled": True, "error": "cancelled", "code": "cancelled"}, a.format)
        return EXIT_CANCEL
    except CaptureError as e:
        if a.notify:
            notify("OCR failed", str(e), urgency="normal")
        _emit({"ok": False, "error": str(e), "code": "capture"}, a.format)
        return EXIT_ERR

    if a.format == "json":
        sys.stderr.write("##PHASE ocr\n")
        sys.stderr.flush()

    options = dict(DET_PRESETS.get(a.detection, {}))
    options.update(
        {
            "script": a.script,
            "drop_score": a.min_confidence,
            "try_rotate_180": a.rotate180,
        }
    )
    for k in ("box_thresh", "det_thresh", "unclip_ratio"):
        v = getattr(a, k)
        if v is not None:
            options[k] = v

    req = {
        "image": str(path),
        "source": src,
        "options": options,
        "mode": a.mode,
        "columns": a.columns,
        "upscale": not a.no_upscale,
        "grayscale": a.grayscale,
        "history": 0 if a.no_history else a.history,
        "history_images": not a.no_history_images,
    }
    try:
        res = _ocr(req, use_daemon=not a.no_daemon and a.idle != 0, idle=a.idle, threads=a.threads)
    except Exception as e:  # engine errors in in-process mode
        res = {"ok": False, "error": str(e), "code": type(e).__name__}

    if res.get("ok"):
        text = res.get("text", "")
        if a.copy and text:
            res["copied"] = copy_text(text)
        if a.notify:
            if text:
                n = res.get("line_count", 0)
                notify(("Text copied" if res.get("copied") else "Text recognised") + f" ({n} line{'s' if n != 1 else ''})", text)
            else:
                notify("No text found", "The selected image contains no recognisable text.", urgency="low")
    elif a.notify:
        notify("OCR failed", res.get("error", "unknown error"))
    _emit(res, a.format)
    return EXIT_OK if res.get("ok") else EXIT_ERR


def cmd_serve(a) -> int:
    from .server import serve

    return serve(idle=a.idle, threads=a.threads, preload=not a.no_preload)


def cmd_stop(a) -> int:
    r = _request({"cmd": "stop"}, timeout=3)
    print(json.dumps({"ok": True, "was_running": bool(r)}))
    return EXIT_OK


def cmd_warmup(a) -> int:
    r = _request({"cmd": "warmup", "threads": a.threads, "idle": a.idle}, timeout=60)
    if r is None and _spawn_server(a.idle, a.threads):
        r = _request({"cmd": "warmup", "threads": a.threads}, timeout=60)
    print(json.dumps(r or {"ok": False, "error": "server not reachable"}))
    return EXIT_OK if r and r.get("ok") else EXIT_ERR


def _module_ok(name: str) -> str | None:
    try:
        m = __import__(name)
        return getattr(m, "__version__", "ok")
    except Exception:
        return None


def cmd_status(a) -> int:
    manifest = {}
    mf = MODELS_DIR / "manifest.json"
    if mf.exists():
        try:
            manifest = json.loads(mf.read_text(encoding="utf-8"))
        except ValueError:
            pass
    from .packs import PACKS

    installed_packs = {k: v for k, v in (manifest.get("packs") or {}).items() if (MODELS_DIR / v.get("file", "-")).exists()}
    deps = {m: _module_ok(m) for m in ("numpy", "cv2", "onnxruntime", "pyclipper", "PIL")}
    models_ok = all((MODELS_DIR / f).exists() for f in ("det.onnx", "rec.onnx", "rec_dict.json"))
    server = _request({"cmd": "ping"}, timeout=2)
    tools = {t: bool(shutil.which(t)) for t in ("dms", "wl-paste", "wl-copy", "grim", "slurp", "rsvg-convert")}
    size = sum(f.stat().st_size for f in MODELS_DIR.rglob("*") if f.is_file()) if MODELS_DIR.exists() else 0
    out = {
        "ok": models_ok and all(deps[m] for m in ("numpy", "cv2", "onnxruntime")),
        "version": __version__,
        "protocol": PROTOCOL,
        "python": sys.version.split()[0],
        "executable": sys.executable,
        "data_dir": str(DATA_DIR),
        "models_dir": str(MODELS_DIR),
        "models_installed": models_ok,
        "models_size_mb": round(size / 1048576, 1),
        "model": {"family": manifest.get("family"), "tier": manifest.get("tier"), "source": manifest.get("source"), "converted_at": manifest.get("converted_at")},
        "packs_installed": installed_packs,
        "packs_available": {k: {"label": v[1], "languages": v[2]} for k, v in PACKS.items()},
        "deps": deps,
        "tools": tools,
        "server": {"running": bool(server and server.get("ok")), **({k: server.get(k) for k in ("pid", "idle", "uptime", "requests", "engine")} if server else {})},
        "cpu_count": os.cpu_count(),
    }
    print(json.dumps(out, ensure_ascii=False, indent=None if a.compact else 2))
    return EXIT_OK


def cmd_history(a) -> int:
    from . import history

    if a.action == "list":
        print(json.dumps(history.list_entries(a.limit), ensure_ascii=False))
    elif a.action == "get":
        e = history.get(a.id or "")
        print(json.dumps({"ok": bool(e), **(e or {"error": "not found"})}, ensure_ascii=False))
    elif a.action == "delete":
        print(json.dumps({"ok": history.delete(a.id or "")}))
    elif a.action == "update":
        text = sys.stdin.read()
        print(json.dumps({"ok": history.update_text(a.id or "", text)}))
    elif a.action == "clear":
        print(json.dumps({"ok": True, "removed": history.clear()}))
    return EXIT_OK


def cmd_bench(a) -> int:
    from .engine import OcrOptions
    from .imageio import load_image, prepare
    from .pipeline import Pipeline

    p = Pipeline(MODELS_DIR, threads=a.threads)
    img = prepare(load_image(a.image))
    opts = OcrOptions.from_dict(dict(DET_PRESETS[a.detection], script=a.script))
    p.engine.run(img, opts)
    times = []
    for _ in range(a.runs):
        t = time.perf_counter()
        r = p.engine.run(img, opts)
        times.append((time.perf_counter() - t) * 1000)
    print(json.dumps({"threads": p.engine.threads, "runs": a.runs, "median_ms": round(sorted(times)[len(times) // 2], 1), "min_ms": round(min(times), 1), "boxes": r.timings["boxes"], "last": r.timings}))
    return EXIT_OK


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="duxocr", description="PP-OCRv6 OCR for Dux Shell (CPU, ONNX Runtime)")
    ap.add_argument("--version", action="version", version=f"duxocr {__version__}")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("scan", help="capture/load an image and recognise its text")
    s.add_argument("input", nargs="?", help="image path, file:// URI or http(s) URL")
    s.add_argument("--source", choices=["region", "full", "window", "all", "last", "clipboard", "primary", "file", "stdin"])
    s.add_argument("--format", choices=["json", "text"], default="text")
    s.add_argument("--mode", choices=["lines", "paragraphs", "layout", "single"], default="lines")
    s.add_argument("--columns", action="store_true", help="detect multi-column layouts (documents)")
    s.add_argument("--script", default="default", help="recogniser(s): default, or a pack name, e.g. 'default,cyrillic'")
    s.add_argument("--detection", choices=list(DET_PRESETS), default="balanced")
    s.add_argument("--min-confidence", type=float, default=0.5)
    s.add_argument("--box-thresh", type=float)
    s.add_argument("--det-thresh", type=float)
    s.add_argument("--unclip-ratio", type=float)
    s.add_argument("--rotate180", action="store_true", help="also try reading low-confidence lines upside down")
    s.add_argument("--grayscale", action="store_true")
    s.add_argument("--no-upscale", action="store_true")
    s.add_argument("--copy", action="store_true", help="copy the recognised text to the clipboard")
    s.add_argument("--notify", action="store_true", help="show a desktop notification with the result")
    s.add_argument("--no-confirm", action="store_true", help="region capture: finish on mouse release")
    s.add_argument("--delay", type=float, default=0.0, help="seconds to wait before a screen capture")
    s.add_argument("--history", type=int, default=30, help="keep this many scans in history (0 = off)")
    s.add_argument("--no-history", action="store_true")
    s.add_argument("--no-history-images", action="store_true")
    s.add_argument("--threads", type=int, default=0, help="CPU threads (0 = auto)")
    s.add_argument("--idle", type=float, default=300, help="server idle timeout in s (0 = no server, -1 = never exit)")
    s.add_argument("--no-daemon", action="store_true", help="run in-process (no background server)")
    s.set_defaults(func=cmd_scan)

    s = sub.add_parser("serve", help="run the OCR server in the foreground")
    s.add_argument("--idle", type=float, default=300)
    s.add_argument("--threads", type=int, default=0)
    s.add_argument("--no-preload", action="store_true")
    s.set_defaults(func=cmd_serve)

    s = sub.add_parser("stop", help="stop the background server")
    s.set_defaults(func=cmd_stop)

    s = sub.add_parser("warmup", help="start the server and load the models")
    s.add_argument("--idle", type=float, default=300)
    s.add_argument("--threads", type=int, default=0)
    s.set_defaults(func=cmd_warmup)

    s = sub.add_parser("status", help="installation / server health as JSON")
    s.add_argument("--compact", action="store_true")
    s.set_defaults(func=cmd_status)

    s = sub.add_parser("history", help="scan history")
    s.add_argument("action", choices=["list", "get", "delete", "update", "clear"])
    s.add_argument("id", nargs="?")
    s.add_argument("--limit", type=int, default=100)
    s.set_defaults(func=cmd_history)

    s = sub.add_parser("bench", help="benchmark the engine on an image")
    s.add_argument("image")
    s.add_argument("--runs", type=int, default=5)
    s.add_argument("--threads", type=int, default=0)
    s.add_argument("--detection", choices=list(DET_PRESETS), default="balanced")
    s.add_argument("--script", default="default")
    s.set_defaults(func=cmd_bench)

    a = ap.parse_args(argv)
    return a.func(a)


if __name__ == "__main__":
    sys.exit(main())
