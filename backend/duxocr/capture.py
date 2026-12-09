"""Image acquisition (screen, clipboard, URL) and desktop integration (copy, notify).

Screen capture prefers Dux Shell's own `dms screenshot` (native region selector
on niri/Hyprland/Sway/...), falling back to grim + slurp.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path

from .paths import runtime_dir


class CaptureError(Exception):
    pass


class Cancelled(Exception):
    pass


IMAGE_MIME_PREFERENCE = [
    "image/png",
    "image/webp",
    "image/jpeg",
    "image/jpg",
    "image/bmp",
    "image/tiff",
    "image/gif",
    "image/avif",
    "image/x-portable-pixmap",
    "image/svg+xml",
]
MIME_EXT = {
    "image/png": ".png",
    "image/webp": ".webp",
    "image/jpeg": ".jpg",
    "image/jpg": ".jpg",
    "image/bmp": ".bmp",
    "image/tiff": ".tiff",
    "image/gif": ".gif",
    "image/avif": ".avif",
    "image/x-portable-pixmap": ".ppm",
    "image/svg+xml": ".svg",
}
IMAGE_EXT = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".tif", ".tiff", ".gif", ".avif", ".ppm", ".pgm", ".pbm", ".svg", ".svgz", ".jxl", ".heic", ".ico"}
MAX_DOWNLOAD = 50 * 1024 * 1024


def _tmp(ext: str) -> Path:
    d = runtime_dir() / "inputs"
    d.mkdir(mode=0o700, exist_ok=True)
    # drop leftovers older than an hour
    now = time.time()
    for f in d.iterdir():
        try:
            if now - f.stat().st_mtime > 3600:
                f.unlink()
        except OSError:
            pass
    return d / f"in-{int(now * 1000)}-{os.getpid()}{ext}"


def _run(cmd: list[str], timeout: float | None = None, stdout=None) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, stdout=stdout if stdout is not None else subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    except FileNotFoundError as e:
        raise CaptureError(f"command not found: {cmd[0]}") from e
    except subprocess.TimeoutExpired as e:
        raise CaptureError(f"{cmd[0]} timed out") from e


# ------------------------------------------------------------------ screen
def capture_screen(mode: str = "region", no_confirm: bool = False, delay: float = 0.0) -> Path:
    """mode: region | full | window | all | last"""
    if delay > 0:
        time.sleep(min(delay, 30))
    out = _tmp(".png")
    if shutil.which("dms"):
        cmd = ["dms", "screenshot", mode, "--stdout", "--no-clipboard", "--no-file", "--no-notify"]
        if mode == "region" and no_confirm:
            cmd.append("--no-confirm")
        with open(out, "wb") as f:
            r = _run(cmd, timeout=600, stdout=f)
        if r.returncode == 0 and out.stat().st_size > 0:
            return out
        out.unlink(missing_ok=True)
        err = (r.stderr or b"").decode(errors="replace").strip()
        if mode in ("region", "last") and (r.returncode != 0 and ("cancel" in err.lower() or not err)):
            raise Cancelled("selection cancelled")
        if mode == "region" and r.returncode != 0 and "selector" in err.lower():
            raise CaptureError("another region selector is already open")
        if not shutil.which("grim"):
            raise CaptureError(err.splitlines()[-1] if err else "screenshot failed")

    # grim / slurp fallback
    if not shutil.which("grim"):
        raise CaptureError("no screenshot tool found (need dms or grim)")
    cmd = ["grim"]
    if mode in ("region", "last"):
        if not shutil.which("slurp"):
            raise CaptureError("slurp is required for region capture")
        r = _run(["slurp"], timeout=600)
        if r.returncode != 0:
            raise Cancelled("selection cancelled")
        cmd += ["-g", r.stdout.decode().strip()]
    cmd.append(str(out))
    r = _run(cmd, timeout=60)
    if r.returncode != 0 or not out.exists():
        raise CaptureError("grim failed: " + (r.stderr or b"").decode(errors="replace").strip())
    return out


# --------------------------------------------------------------- clipboard
def _wl_paste(args: list[str], out: Path | None = None) -> subprocess.CompletedProcess:
    if not shutil.which("wl-paste"):
        raise CaptureError("wl-paste not found (install wl-clipboard)")
    if out is not None:
        with open(out, "wb") as f:
            return _run(["wl-paste", "--no-newline", *args], timeout=10, stdout=f)
    return _run(["wl-paste", "--no-newline", *args], timeout=10)


def _uri_to_path(uri: str) -> Path | None:
    uri = uri.strip()
    if uri.startswith("file://"):
        p = urllib.parse.unquote(urllib.parse.urlparse(uri).path)
        return Path(p)
    if uri.startswith("/"):
        return Path(uri)
    return None


def clipboard_image(primary: bool = False) -> Path:
    """Fetch an image from the clipboard: raw image data, a copied file, or an image URL."""
    sel = ["--primary"] if primary else []
    r = _wl_paste([*sel, "--list-types"])
    if r.returncode != 0:
        raise CaptureError("clipboard is empty")
    types = [t.strip() for t in r.stdout.decode(errors="replace").splitlines() if t.strip()]

    mime = next((m for m in IMAGE_MIME_PREFERENCE if m in types), None)
    if mime is None:
        mime = next((t for t in types if t.startswith("image/")), None)
    if mime:
        out = _tmp(MIME_EXT.get(mime, ".img"))
        r = _wl_paste([*sel, "--type", mime], out)
        if r.returncode == 0 and out.stat().st_size > 0:
            return out
        out.unlink(missing_ok=True)

    # A file copied in a file manager
    if "text/uri-list" in types or "x-special/gnome-copied-files" in types:
        r = _wl_paste([*sel, "--type", "text/uri-list"])
        if r.returncode == 0:
            for line in r.stdout.decode(errors="replace").splitlines():
                p = _uri_to_path(line)
                if p and p.suffix.lower() in IMAGE_EXT and p.is_file():
                    return p

    # Plain text holding a path or an image URL
    text_type = next((t for t in ("text/plain;charset=utf-8", "UTF8_STRING", "text/plain") if t in types), None)
    if text_type:
        r = _wl_paste([*sel, "--type", text_type])
        txt = r.stdout.decode(errors="replace").strip() if r.returncode == 0 else ""
        if txt and "\n" not in txt and len(txt) < 4096:
            p = _uri_to_path(txt)
            if p and p.suffix.lower() in IMAGE_EXT and p.is_file():
                return p
            if txt.startswith(("http://", "https://")):
                return download(txt)
    raise CaptureError("no image in clipboard")


# -------------------------------------------------------------------- url
def download(url: str) -> Path:
    if not url.startswith(("http://", "https://")):
        raise CaptureError("only http(s) URLs are supported")
    req = urllib.request.Request(url, headers={"User-Agent": "dux-ocr/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            ctype = resp.headers.get("Content-Type", "").split(";")[0].strip().lower()
            if ctype and not (ctype.startswith("image/") or ctype == "application/octet-stream"):
                raise CaptureError(f"URL is not an image ({ctype})")
            ext = MIME_EXT.get(ctype) or Path(urllib.parse.urlparse(url).path).suffix.lower() or ".img"
            out = _tmp(ext if ext in IMAGE_EXT or ext == ".img" else ".img")
            size = 0
            with open(out, "wb") as f:
                while True:
                    chunk = resp.read(1 << 16)
                    if not chunk:
                        break
                    size += len(chunk)
                    if size > MAX_DOWNLOAD:
                        out.unlink(missing_ok=True)
                        raise CaptureError("image is larger than 50 MB")
                    f.write(chunk)
            return out
    except CaptureError:
        raise
    except Exception as e:  # network errors
        raise CaptureError(f"download failed: {e}") from e


def resolve_input(src: str) -> Path:
    """A path, file:// URI or http(s) URL -> local file path."""
    src = src.strip()
    if src.startswith(("http://", "https://")):
        return download(src)
    p = _uri_to_path(src) if src.startswith("file://") else Path(os.path.expanduser(src))
    if p is None or not p.is_file():
        raise CaptureError(f"file not found: {src}")
    return p


# ------------------------------------------------------------- integration
def copy_text(text: str) -> bool:
    if shutil.which("wl-copy"):
        try:
            p = subprocess.Popen(["wl-copy", "--type", "text/plain;charset=utf-8"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            p.communicate(text.encode("utf-8"), timeout=5)
            return p.returncode == 0
        except Exception:
            pass
    if shutil.which("dms"):
        return _run(["dms", "clipboard", "copy", text], timeout=5).returncode == 0
    return False


def notify(summary: str, body: str = "", icon: str = "document_scanner", urgency: str = "normal") -> None:
    body = body if len(body) <= 400 else body[:397] + "..."
    try:
        if shutil.which("dms"):
            subprocess.Popen(["dms", "notify", "-a", "Dux OCR", "-u", urgency, "-e", summary, body], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        elif shutil.which("notify-send"):
            subprocess.Popen(["notify-send", "-a", "Dux OCR", "-u", urgency, "-e", summary, body], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except Exception:
        pass
