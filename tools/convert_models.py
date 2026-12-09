#!/usr/bin/env python3
"""
Convert PaddleOCR safetensors checkpoints to ONNX for CPU inference.

Default (always converted):
    PaddlePaddle/PP-OCRv6_small_det_safetensors  ->  det.onnx
    PaddlePaddle/PP-OCRv6_small_rec_safetensors  ->  rec.onnx + rec_dict.json

PP-OCRv6 small recognises Chinese (simplified + traditional), English,
Japanese and most Western-European Latin text. Scripts it does not cover can be
added as optional "script packs" built from PaddleOCR's PP-OCRv5 mobile
language recognisers (they share the detector):

    --packs cyrillic,korean,...   ->  packs/<name>/rec.onnx + rec_dict.json

Requirements (only for this one-off conversion, NOT at runtime):
    torch (CPU build is fine), transformers>=5.20, onnx, onnxruntime, safetensors,
    huggingface_hub

Exported graphs
---------------
det.onnx
    input  x     float32 [1, 3, H, W]   BGR, (x/255 - mean)/std, H/W multiples of 32
    output prob  float32 [1, 1, H, W]   text probability map (sigmoid applied)

rec.onnx (all recognisers)
    input  x     float32 [N, 3, 48, W]  BGR, (x/255 - 0.5)/0.5, right-padded with 0
    output index int64   [N, T]         argmax class per CTC time step (0 = blank)
           score float32 [N, T]         softmax probability of that class

The recogniser heads have up to 18 710 classes. Rather than shipping the full
[N, T, C] softmax out of the graph, argmax and its probability are taken
in-graph, which keeps CTC decoding cheap and avoids large array copies.

Every export is verified against the PyTorch reference; with --official-dir the
PP-OCRv6 exports are also compared with PaddlePaddle's own ONNX release.

Usage:
    python convert_models.py --out ~/.local/share/dux-ocr/models [--packs cyrillic] [--src DIR]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

import numpy as np

DET_REPO = "PaddlePaddle/PP-OCRv6_small_det_safetensors"
REC_REPO = "PaddlePaddle/PP-OCRv6_small_rec_safetensors"
OPSET = 17

# name -> (repo, human label, languages); shared with the backend
def _load_packs() -> dict:
    import importlib.util

    f = Path(__file__).resolve().parent.parent / "backend" / "duxocr" / "packs.py"
    spec = importlib.util.spec_from_file_location("duxocr_packs", f)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.PACKS


PACKS = _load_packs()


def log(msg: str) -> None:
    print(f"[convert] {msg}", flush=True)


def fetch(repo: str, src: Path | None) -> Path:
    """Return a local directory containing the HF repo files (src/<repo-name> if present)."""
    if src is not None:
        cand = src / repo.split("/")[-1]
        if (cand / "model.safetensors").exists():
            return cand
    from huggingface_hub import snapshot_download

    log(f"downloading {repo} ...")
    return Path(snapshot_download(repo_id=repo))


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def export_det(src_dir: Path, out: Path) -> None:
    import torch
    from transformers import AutoModelForObjectDetection

    log("loading detector ...")
    model = AutoModelForObjectDetection.from_pretrained(str(src_dir)).eval()

    # Find which output field carries the sigmoid probability map.
    with torch.no_grad():
        probe = model(pixel_values=torch.zeros(1, 3, 64, 64))
    attr = next((n for n in ("logits", "last_hidden_state", "pred_masks") if getattr(probe, n, None) is not None), 0)

    class Det(torch.nn.Module):
        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, x):
            o = self.m(pixel_values=x)
            return o[attr] if isinstance(attr, int) else getattr(o, attr)

    wrapped = Det(model).eval()
    log("exporting det.onnx ...")
    torch.onnx.export(
        wrapped,
        (torch.randn(1, 3, 640, 640),),
        str(out),
        input_names=["x"],
        output_names=["prob"],
        dynamic_axes={"x": {2: "h", 3: "w"}, "prob": {2: "h", 3: "w"}},
        opset_version=OPSET,
        do_constant_folding=True,
        dynamo=False,
    )
    verify(wrapped, out, [(1, 3, 640, 640), (1, 3, 320, 960), (1, 3, 1024, 736)], "det")


def export_rec(src_dir: Path, out: Path, dict_out: Path) -> int:
    import torch
    from transformers import AutoModelForTextRecognition

    log(f"loading recognizer from {src_dir.name} ...")
    model = AutoModelForTextRecognition.from_pretrained(str(src_dir)).eval()

    class Rec(torch.nn.Module):
        """Full model (softmax head) followed by in-graph argmax / max-prob."""

        def __init__(self, m):
            super().__init__()
            self.m = m

        def forward(self, x):
            probs = self.m(pixel_values=x).last_hidden_state  # [N, T, C]
            score, index = probs.max(dim=-1)
            return index, score

    wrapped = Rec(model).eval()
    log(f"exporting {out.parent.name}/{out.name} ...")
    torch.onnx.export(
        wrapped,
        (torch.randn(2, 3, 48, 320),),
        str(out),
        input_names=["x"],
        output_names=["index", "score"],
        dynamic_axes={"x": {0: "n", 3: "w"}, "index": {0: "n", 1: "t"}, "score": {0: "n", 1: "t"}},
        opset_version=OPSET,
        do_constant_folding=True,
        dynamo=False,
    )
    verify(wrapped, out, [(1, 3, 48, 320), (3, 3, 48, 160), (2, 3, 48, 1200)], "rec")

    pp = json.loads((src_dir / "preprocessor_config.json").read_text(encoding="utf-8"))
    chars = pp.get("character_list")
    if not chars:
        raise SystemExit(f"{src_dir}: preprocessor_config.json has no character_list")
    head = getattr(model.config, "head_out_channels", None)
    if head is not None and head != len(chars):
        raise SystemExit(f"dictionary size {len(chars)} != head size {head}")
    dict_out.write_text(json.dumps(chars, ensure_ascii=False), encoding="utf-8")
    log(f"wrote {dict_out.parent.name}/{dict_out.name} ({len(chars)} entries)")
    return len(chars)


def verify(torch_model, onnx_path: Path, shapes, kind: str) -> None:
    import onnxruntime as ort
    import torch

    sess = ort.InferenceSession(str(onnx_path), providers=["CPUExecutionProvider"])
    rng = np.random.default_rng(0)
    for shp in shapes:
        x = rng.standard_normal(shp).astype(np.float32)
        with torch.no_grad():
            ref = torch_model(torch.from_numpy(x))
        got = sess.run(None, {"x": x})
        if kind == "det":
            err = float(np.abs(ref.numpy() - got[0]).max())
            log(f"  det {shp}: max |torch - onnx| = {err:.2e}")
            if err > 1e-3:
                raise SystemExit("det export mismatch")
        else:
            ri, rp = ref[0].numpy(), ref[1].numpy()
            agree = float((ri == got[0]).mean())
            err = float(np.abs(rp - got[1]).max())
            log(f"  rec {shp}: argmax agreement {agree * 100:.2f}%  max prob err {err:.2e}")
            if agree < 0.999 or err > 1e-3:
                raise SystemExit("rec export mismatch")


def compare_official(det: Path, rec: Path, official: Path) -> None:
    """Optional cross-check against PaddlePaddle's own ONNX export."""
    import onnxruntime as ort

    rng = np.random.default_rng(1)
    pairs = [
        (det, official / "PP-OCRv6_small_det_onnx" / "inference.onnx", (1, 3, 640, 640), "det"),
        (rec, official / "PP-OCRv6_small_rec_onnx" / "inference.onnx", (2, 3, 48, 320), "rec"),
    ]
    for ours, theirs, shp, kind in pairs:
        if not theirs.exists():
            log(f"  (official {kind} model not found at {theirs}, skipping)")
            continue
        a = ort.InferenceSession(str(ours), providers=["CPUExecutionProvider"])
        b = ort.InferenceSession(str(theirs), providers=["CPUExecutionProvider"])
        x = rng.uniform(-2, 2, shp).astype(np.float32)
        oa = a.run(None, {"x": x})
        ob = b.run(None, {b.get_inputs()[0].name: x})[0]
        if kind == "det":
            log(f"  vs official det: max abs diff {float(np.abs(oa[0] - ob).max()):.2e}")
        else:
            log(
                f"  vs official rec: argmax agreement {float((ob.argmax(-1) == oa[0]).mean()) * 100:.2f}%, "
                f"max prob diff {float(np.abs(ob.max(-1) - oa[1]).max()):.2e}"
            )


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, type=Path, help="output model directory")
    ap.add_argument("--src", type=Path, default=None, help="directory holding already-downloaded HF repos")
    ap.add_argument("--official-dir", type=Path, default=None, help="directory with official *_onnx repos to cross-check")
    ap.add_argument("--packs", default="", help=f"comma-separated script packs: {','.join(PACKS)} (or 'all')")
    ap.add_argument("--packs-only", action="store_true", help="only (re)build the requested packs, keep the base models")
    ap.add_argument("--list-packs", action="store_true", help="print available packs as JSON and exit")
    args = ap.parse_args()

    if args.list_packs:
        print(json.dumps({k: {"label": v[1], "languages": v[2], "source": v[0]} for k, v in PACKS.items()}, indent=2))
        return

    import torch
    import transformers

    torch.set_grad_enabled(False)
    args.out.mkdir(parents=True, exist_ok=True)
    t0 = time.time()

    packs = [p.strip() for p in args.packs.split(",") if p.strip()]
    if packs == ["all"]:
        packs = list(PACKS)
    unknown = [p for p in packs if p not in PACKS]
    if unknown:
        raise SystemExit(f"unknown pack(s): {', '.join(unknown)}; available: {', '.join(PACKS)}")

    manifest_path = args.out / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {}

    if not args.packs_only:
        det_out = args.out / "det.onnx"
        rec_out = args.out / "rec.onnx"
        export_det(fetch(DET_REPO, args.src), det_out)
        n = export_rec(fetch(REC_REPO, args.src), rec_out, args.out / "rec_dict.json")
        if args.official_dir:
            compare_official(det_out, rec_out, args.official_dir)
        manifest.update(
            {
                "family": "PP-OCRv6",
                "tier": "small",
                "source": {"det": DET_REPO, "rec": REC_REPO},
                "det": {"file": "det.onnx", "sha256": sha256(det_out)},
                "rec": {"file": "rec.onnx", "dict": "rec_dict.json", "classes": n, "sha256": sha256(rec_out)},
                "opset": OPSET,
                "converted_with": {"torch": torch.__version__, "transformers": transformers.__version__},
                "converted_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
            }
        )

    manifest.setdefault("packs", {})
    for name in packs:
        repo, label, langs = PACKS[name]
        d = args.out / "packs" / name
        d.mkdir(parents=True, exist_ok=True)
        n = export_rec(fetch(repo, args.src), d / "rec.onnx", d / "rec_dict.json")
        manifest["packs"][name] = {
            "label": label,
            "languages": langs,
            "source": repo,
            "file": f"packs/{name}/rec.onnx",
            "dict": f"packs/{name}/rec_dict.json",
            "classes": n,
        }

    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    log(f"done in {time.time() - t0:.1f}s -> {args.out}")


if __name__ == "__main__":
    sys.exit(main())
