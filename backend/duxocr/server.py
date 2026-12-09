"""Background OCR server.

Keeps the ONNX sessions loaded between scans (cold start ~1 s, warm scan of a
typical region ~0.1-0.3 s) and exits by itself after an idle period so the
~150 MB of model memory is returned when OCR isn't being used.

Protocol: one JSON object per line over a Unix socket in $XDG_RUNTIME_DIR.
"""

from __future__ import annotations

import json
import os
import signal
import socket
import socketserver
import sys
import threading
import time
import traceback
from pathlib import Path

from . import PROTOCOL, __version__
from .paths import MODELS_DIR, socket_path
from .pipeline import Pipeline


class _State:
    def __init__(self, idle: float, threads: int, model_dir: Path):
        self.idle = idle
        self.threads = threads
        self.model_dir = model_dir
        self.last = time.monotonic()
        self.busy = 0
        self.lock = threading.Lock()
        self.pipeline: Pipeline | None = None
        self.started = time.time()
        self.requests = 0

    def get_pipeline(self, threads: int | None) -> Pipeline:
        with self.lock:
            want = threads if threads and threads > 0 else self.threads
            if self.pipeline is None or (threads and self.pipeline.engine.threads != want):
                self.pipeline = Pipeline(self.model_dir, threads=want)
                self.threads = self.pipeline.engine.threads
            return self.pipeline


class Handler(socketserver.StreamRequestHandler):
    timeout = 300

    def handle(self):
        st: _State = self.server.state  # type: ignore[attr-defined]
        try:
            line = self.rfile.readline(1 << 20)
            if not line:
                return
            req = json.loads(line)
        except Exception as e:
            self._send({"ok": False, "error": f"bad request: {e}"})
            return
        cmd = req.get("cmd")
        st.last = time.monotonic()
        st.busy += 1
        try:
            if "idle" in req and req["idle"] is not None:
                st.idle = float(req["idle"])
            if cmd == "ping":
                info = st.pipeline.engine.info() if st.pipeline else None
                self._send({"ok": True, "version": __version__, "protocol": PROTOCOL, "pid": os.getpid(), "idle": st.idle, "uptime": round(time.time() - st.started), "requests": st.requests, "engine": info})
            elif cmd == "warmup":
                p = st.get_pipeline(req.get("threads"))
                p.engine.warmup()
                self._send({"ok": True, "engine": p.engine.info()})
            elif cmd == "ocr":
                st.requests += 1
                p = st.get_pipeline(req.get("threads"))
                res = p.process(req)
                self._send(res)
            elif cmd == "stop":
                self._send({"ok": True})
                threading.Thread(target=self.server.shutdown, daemon=True).start()
            else:
                self._send({"ok": False, "error": f"unknown command: {cmd}"})
        except Exception as e:
            traceback.print_exc()
            self._send({"ok": False, "error": str(e), "code": type(e).__name__})
        finally:
            st.busy -= 1
            st.last = time.monotonic()

    def _send(self, obj):
        try:
            self.wfile.write((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
            self.wfile.flush()
        except BrokenPipeError:
            pass


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    allow_reuse_address = True


def _socket_alive(path: Path) -> bool:
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(1.0)
            s.connect(str(path))
            s.sendall(b'{"cmd":"ping"}\n')
            return bool(s.recv(16))
    except OSError:
        return False


def serve(idle: float = 300.0, threads: int = 0, model_dir: Path = MODELS_DIR, preload: bool = True) -> int:
    path = socket_path()
    if path.exists():
        if _socket_alive(path):
            print("dux-ocr server already running", file=sys.stderr)
            return 0
        path.unlink()

    state = _State(idle, threads, Path(model_dir))
    old_umask = os.umask(0o177)
    try:
        srv = Server(str(path), Handler)
    finally:
        os.umask(old_umask)
    srv.state = state  # type: ignore[attr-defined]

    def watchdog():
        while True:
            time.sleep(2.0)
            if state.idle > 0 and state.busy == 0 and time.monotonic() - state.last > state.idle:
                srv.shutdown()
                return
            if not path.exists():  # socket removed from under us
                srv.shutdown()
                return

    threading.Thread(target=watchdog, daemon=True).start()
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=srv.shutdown, daemon=True).start())

    if preload:
        def _preload():
            try:
                state.get_pipeline(None).engine.warmup()
            except Exception:
                traceback.print_exc()

        threading.Thread(target=_preload, daemon=True).start()

    try:
        srv.serve_forever(poll_interval=0.5)
    finally:
        srv.server_close()
        try:
            path.unlink()
        except OSError:
            pass
    return 0
