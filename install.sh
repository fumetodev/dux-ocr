#!/usr/bin/env bash
# Dux OCR - backend installer
#
# Creates a private Python environment with ONNX Runtime (CPU) and converts the
# PP-OCRv6 small safetensors checkpoints from Hugging Face to ONNX.
#
#   ./install.sh                      install runtime + convert models (default)
#   ./install.sh --packs cyrillic     also build optional script packs
#   ./install.sh --packs-only korean  only add packs to an existing install
#   ./install.sh --models official    use PaddlePaddle's pre-exported ONNX instead of converting
#   ./install.sh --force              rebuild venv and models
#   ./install.sh --uninstall          remove venv, models, history and launcher
#
# Lines starting with "##" are machine-readable progress for the plugin UI:
#   ##STEP <percent> <message>     ##DONE     ##ERROR <message>
set -Eeuo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/dux-ocr"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/dux-ocr"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/dux-ocr"
VENV="$DATA_DIR/venv"
MODELS="$DATA_DIR/models"
CONVERT_VENV="$CACHE_DIR/convert-venv"
BIN_DIR="$HOME/.local/bin"
LAUNCHER="$BIN_DIR/duxocr"

MODEL_SOURCE="convert"
PACKS=""
PACKS_ONLY=0
FORCE=0
KEEP_CONVERT=0
NO_LAUNCHER=0
UNINSTALL=0

step()  { echo "##STEP $1 $2"; }
die()   { echo "##ERROR $*"; echo "error: $*" >&2; exit 1; }
trap 'die "installer failed at line $LINENO"' ERR

while [[ $# -gt 0 ]]; do
    case "$1" in
        --models) MODEL_SOURCE="$2"; shift 2 ;;
        --packs) PACKS="$2"; shift 2 ;;
        --packs-only) PACKS="$2"; PACKS_ONLY=1; shift 2 ;;
        --force) FORCE=1; shift ;;
        --keep-convert-env) KEEP_CONVERT=1; shift ;;
        --no-launcher) NO_LAUNCHER=1; shift ;;
        --uninstall) UNINSTALL=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
done

if [[ $UNINSTALL -eq 1 ]]; then
    step 10 "Stopping server"
    [[ -x "$VENV/bin/python" ]] && "$VENV/bin/python" "$PLUGIN_DIR/backend/duxocr.py" stop >/dev/null 2>&1 || true
    step 50 "Removing files"
    rm -rf "$DATA_DIR" "$STATE_DIR" "$CACHE_DIR"
    if [[ -f "$LAUNCHER" ]] && grep -q "dux-ocr" "$LAUNCHER"; then rm -f "$LAUNCHER"; fi
    step 100 "Uninstalled"
    echo "##DONE"
    exit 0
fi

# ---------------------------------------------------------------- python ---
PY=""
for cand in python3.14 python3.13 python3.12 python3.11 python3; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null; then
        PY="$(command -v "$cand")"; break
    fi
done
HAVE_UV=0
command -v uv >/dev/null 2>&1 && HAVE_UV=1
[[ -z "$PY" && $HAVE_UV -eq 0 ]] && die "Python >= 3.10 (or uv) is required"

mkvenv() {  # mkvenv <dir>
    if [[ $HAVE_UV -eq 1 ]]; then
        uv venv -q --allow-existing ${PY:+--python "$PY"} "$1"
    else
        "$PY" -m venv "$1"
        "$1/bin/python" -m pip install -q --upgrade pip
    fi
}
pipi() {  # pipi <venv> <args...>
    local v="$1"; shift
    if [[ $HAVE_UV -eq 1 ]]; then
        VIRTUAL_ENV="$v" uv pip install -q --python "$v/bin/python" "$@"
    else
        "$v/bin/python" -m pip install -q "$@"
    fi
}

mkdir -p "$DATA_DIR" "$CACHE_DIR"

# -------------------------------------------------------- runtime venv ---
if [[ $PACKS_ONLY -eq 0 ]]; then
    if [[ $FORCE -eq 1 ]]; then rm -rf "$VENV"; fi
    step 5 "Creating Python environment"
    [[ -x "$VENV/bin/python" ]] || mkvenv "$VENV"
    step 15 "Installing ONNX Runtime and image libraries"
    pipi "$VENV" -r "$PLUGIN_DIR/backend/requirements.txt"
    "$VENV/bin/python" -c 'import numpy, cv2, onnxruntime, pyclipper' || die "runtime dependencies failed to import"
fi

# ---------------------------------------------------------------- models ---
need_base=0
if [[ $PACKS_ONLY -eq 0 ]]; then
    if [[ $FORCE -eq 1 || ! -f "$MODELS/det.onnx" || ! -f "$MODELS/rec.onnx" || ! -f "$MODELS/rec_dict.json" ]]; then
        need_base=1
    fi
fi

if [[ $need_base -eq 1 && "$MODEL_SOURCE" == "official" ]]; then
    step 40 "Downloading PaddlePaddle's ONNX export of PP-OCRv6 small"
    mkdir -p "$MODELS"
    "$VENV/bin/python" -I - "$MODELS" <<'PYEOF'
import json, sys, urllib.request, hashlib, time
from pathlib import Path
out = Path(sys.argv[1])
base = "https://huggingface.co/PaddlePaddle/{}/resolve/main/{}"
def get(repo, name, dest):
    with urllib.request.urlopen(base.format(repo, name), timeout=120) as r, open(dest, "wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)
get("PP-OCRv6_small_det_onnx", "inference.onnx", out / "det.onnx")
get("PP-OCRv6_small_rec_onnx", "inference.onnx", out / "rec.onnx")
get("PP-OCRv6_small_rec_safetensors", "preprocessor_config.json", out / "pp.json")
chars = json.loads((out / "pp.json").read_text())["character_list"]
(out / "rec_dict.json").write_text(json.dumps(chars, ensure_ascii=False))
(out / "pp.json").unlink()
mf = out / "manifest.json"
m = json.loads(mf.read_text()) if mf.exists() else {}
m.update({"family": "PP-OCRv6", "tier": "small", "source": {"det": "PaddlePaddle/PP-OCRv6_small_det_onnx", "rec": "PaddlePaddle/PP-OCRv6_small_rec_onnx"},
          "det": {"file": "det.onnx"}, "rec": {"file": "rec.onnx", "dict": "rec_dict.json", "classes": len(chars)},
          "converted_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "official_export": True})
m.setdefault("packs", {})
mf.write_text(json.dumps(m, indent=2, ensure_ascii=False))
PYEOF
    need_base=0
fi

if [[ $need_base -eq 1 || -n "$PACKS" ]]; then
    step 30 "Preparing model converter (PyTorch CPU + transformers, one-off)"
    [[ -x "$CONVERT_VENV/bin/python" ]] || mkvenv "$CONVERT_VENV"
    pipi "$CONVERT_VENV" --index-strategy unsafe-best-match --extra-index-url https://download.pytorch.org/whl/cpu \
        "torch" "transformers>=5.20" onnx onnxruntime safetensors huggingface_hub numpy 2>/dev/null \
        || pipi "$CONVERT_VENV" --extra-index-url https://download.pytorch.org/whl/cpu \
        "torch" "transformers>=5.20" onnx onnxruntime safetensors huggingface_hub numpy
    args=(--out "$MODELS")
    [[ $need_base -eq 0 ]] && args+=(--packs-only)
    [[ -n "$PACKS" ]] && args+=(--packs "$PACKS")
    step 55 "Downloading safetensors and converting to ONNX"
    "$CONVERT_VENV/bin/python" -I "$PLUGIN_DIR/tools/convert_models.py" "${args[@]}" 2>&1 | grep --line-buffered -E '^\[convert\]' || die "model conversion failed"
    [[ -f "$MODELS/det.onnx" ]] || die "model conversion produced no output"
    if [[ $KEEP_CONVERT -eq 0 ]]; then
        step 85 "Removing temporary converter environment"
        rm -rf "$CONVERT_VENV"
    fi
fi

# ------------------------------------------------------------- launcher ---
if [[ $NO_LAUNCHER -eq 0 && $PACKS_ONLY -eq 0 ]]; then
    step 90 "Installing 'duxocr' command"
    mkdir -p "$BIN_DIR"
    cat > "$LAUNCHER" <<EOF
#!/bin/sh
# dux-ocr launcher (generated by $PLUGIN_DIR/install.sh)
exec "$VENV/bin/python" "$PLUGIN_DIR/backend/duxocr.py" "\$@"
EOF
    chmod +x "$LAUNCHER"
fi

# ------------------------------------------------------------ self-test ---
step 95 "Self-test"
"$VENV/bin/python" "$PLUGIN_DIR/backend/duxocr.py" stop >/dev/null 2>&1 || true
"$VENV/bin/python" - "$PLUGIN_DIR/backend" "$MODELS" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import cv2, numpy as np
from duxocr.engine import OcrEngine
img = np.full((80, 420, 3), 255, np.uint8)
cv2.putText(img, "Dux OCR 2026", (12, 56), cv2.FONT_HERSHEY_SIMPLEX, 1.5, (0, 0, 0), 3)
r = OcrEngine(sys.argv[2]).run(img)
text = " ".join(i.text for i in r.items)
print(f"self-test read: {text!r}")
sys.exit(0 if "OCR" in text else 1)
PYEOF
step 100 "Installed"
echo "##DONE"
