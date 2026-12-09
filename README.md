<div align="center">

<img src="assets/logo.svg" width="112" alt="Dux OCR logo">

# Dux OCR

**Grab the text from anything on your screen, offline, in a fraction of a second.**

A [Dux Shell](https://duxlabs.dev) plugin that reads text from a screen region, a window,
the clipboard or image files with **PaddleOCR PP-OCRv6**, running locally on your CPU.

[![License: MIT](https://img.shields.io/badge/license-MIT-8d6be8.svg)](LICENSE)
![Dux Shell plugin](https://img.shields.io/badge/Dux%20Shell-plugin-4f3a9e.svg)
![PP-OCRv6 small](https://img.shields.io/badge/OCR-PP--OCRv6%20small-6f55c7.svg)
![Runs offline](https://img.shields.io/badge/runs-offline%20on%20CPU-2e7d5b.svg)

<img src="assets/screenshots/text-view.png" width="520" alt="Dux OCR showing a scanned page with the recognised text underneath">

</div>

## Highlights

- **Snip and copy.** Press a shortcut, drag a box over any text on screen, let go:
  the text is on your clipboard. No window opens.
- **Private by design.** Everything runs on your computer. No accounts and no
  cloud: the network is only used to install the engine and to fetch an image
  when you scan a link.
- **Fast.** A small server keeps the model in memory. A typical region takes
  0.1–0.3 s; a full 2560×1440 screen takes about 2 s.
- **Reads more than English.** One model handles English, Chinese (simplified
  and traditional), Japanese and Western-European languages. Optional packs add
  Cyrillic, Korean, Arabic, Devanagari, Thai, Greek, Tamil, Telugu and more.
- **See what it read.** The scanned image sits above the text, with every
  detected line outlined, so you can check a result at a glance.
- **Set up from the shell.** Install, repair, add languages and uninstall from
  the plugin settings, with live progress. No root access needed.

## A closer look

<table>
<tr>
<td width="50%"><img src="assets/screenshots/lines-view.png" alt="Lines view with three lines selected and highlighted in the image"></td>
<td width="50%"><img src="assets/screenshots/whole-image.png" alt="The whole image expanded above the recognised text"></td>
</tr>
<tr>
<td><b>Lines view.</b> One row per line. Click a line, or its box in the image,
and the image scrolls to it. Shift+click selects a range, Ctrl+click adds a
line, and Copy takes just those lines.</td>
<td><b>Image on top, text below.</b> The image stays a compact strip until you
want the whole thing. The text underneath is editable before you copy or save
it.</td>
</tr>
</table>

**Also:**

- **Capture sources:** a screen region, the focused window, the whole screen,
  the last region again, a copied image (or a copied image file or URL), files
  from the shell's file browser, or images dropped on the bar icon or the panel.
  Several files can be scanned in one go.
- **Popout or overlay:** the panel drops down from the bar, or opens as an
  overlay centred on screen. The overlay closes with Escape, its X button, a
  click outside it or Alt+Tab, and it keeps your scan and edits for next time.
- **Text layouts:** line by line, paragraphs (wrapped lines joined, hyphens and
  CJK handled), keep layout (indentation and columns kept, good for code and
  tables) or a single line, with optional column detection.
- **Re-read without recapturing:** switch layout or language and the same image
  is read again.
- **History** of recent scans with previews, stored only on your machine in
  `~/.local/state/dux-ocr`. Turn it off any time.
- **Keyboard friendly:** Ctrl+V scans the clipboard, Ctrl+O opens files, ↑/↓
  move through lines (Shift extends the selection), Ctrl+A selects all lines,
  Ctrl+C copies.
- **Scriptable** through `dms ipc call duxOcr …` and a standalone `duxocr`
  command.

## Install

Requirements: Dux Shell, Python 3.10 or newer, `wl-clipboard`. Captures use
Dux Shell's `dms screenshot`, with `grim` and `slurp` as a fallback.

1. Clone the plugin into the shell's plugin folder:

   ```sh
   git clone https://github.com/fumetodev/dux-ocr ~/.config/dms/plugins/DuxOcr
   ```

2. Enable **Dux OCR** under Settings → Plugins, and add its widget to the bar.
3. Open the panel (or the plugin's settings) and click **Install**.

The installer needs no root access. It:

- creates a Python environment in `~/.local/share/dux-ocr` with numpy,
  onnxruntime, opencv-python-headless, pyclipper and pillow (about 120 MB);
- downloads PaddlePaddle's PP-OCRv6 small detection and recognition models and
  converts them to ONNX (51 MB on disk);
- writes the `~/.local/bin/duxocr` launcher and runs a self-test.

You can also run it from a terminal:

```sh
./install.sh                      # runtime + models
./install.sh --packs cyrillic     # also add language packs (see --packs all)
./install.sh --models official    # use PaddlePaddle's own ONNX export instead of converting
./install.sh --uninstall
```

## The snip shortcut

Add this to the `binds {}` section of `~/.config/niri/config.kdl`:

```kdl
Mod+Shift+T { spawn "dms" "ipc" "call" "duxOcr" "snip"; }
```

Press it, drag a box over some text and let go. The text is copied to your
clipboard. The plugin settings show ready-to-copy binds for the other actions.

## Usage

| Action | How |
|---|---|
| Open the panel | Left-click the bar icon |
| Quick scan | Right-click the bar icon (the action is configurable) |
| Scan images or URLs | Drop them on the bar icon or the panel |

IPC (`dms ipc call duxOcr <function>`):

| Function | What it does |
|---|---|
| `snip` | Drag a box and let go: the text is copied, no panel |
| `region`, `window`, `screen`, `last`, `clipboard` | Scan from that source |
| `file <path>` | Scan an image file |
| `toggle` | Open or close the panel (popout or overlay, per the setting) |
| `overlay` | Open or close the centred overlay, whatever the setting |
| `history` | Open the panel on the History tab |
| `copyLast`, `lastText` | Copy or print the last result |
| `status` | Status as JSON |

Standalone CLI (works without the shell):

```sh
duxocr scan --source region --no-confirm --copy --notify
duxocr scan --source file page.png --mode paragraphs --columns
duxocr scan --source clipboard --format json
duxocr scan --source file scan.jpg --script default,cyrillic
duxocr status | jq
duxocr history list
duxocr bench image.png
```

`scan` exits with 0 on success, 1 on an error, 2 when cancelled and 3 when not
installed.

## Accuracy

Character error rate on the synthetic test set from `tests/make_test_images.py`,
measured with `tests/cer.py`. Lower is better.

| Test image | Tesseract 5 | Dux OCR (PP-OCRv6 small) |
|---|---|---|
| Light paragraph | 0 % | 0 % |
| Dark UI text | — | 0 % |
| Small text, code | — | 0 % |
| Chinese | 112 % | 0 % |
| Japanese | 153 % | 0 % |
| German + Russian | 50 % | 0 % (with the Cyrillic pack) |
| Noisy / low contrast | 17 % | 0 % |
| Large dark screenshot | 57 % | 0.2 % |
| Vertical CJK | 100 % | 0 % |
| Rotated | — | 0 % |
| Vietnamese | 20 % | 10.7 % |

**Known limitation:** no PaddleOCR model includes Vietnamese letters with
stacked diacritics (ế, ộ, ẵ, …), so those letters come back without their tone
marks.

## How it works

PaddlePaddle publishes PP-OCRv6 as PyTorch/transformers checkpoints. Running
them directly would mean keeping PyTorch (about 1 GB) installed, so the
installer converts them once with `tools/convert_models.py`:

- both networks are exported to ONNX (opset 17) in a temporary environment that
  is deleted afterwards;
- each export is checked against the original PyTorch model (maximum difference
  about 1e-4) and against PaddlePaddle's official ONNX export (100 % agreement
  on the recognizer's output);
- the recognizer graph includes the argmax, so at runtime only CTC decoding is
  left to do.

At scan time the backend runs text detection (DB post-processing), recognizes
each line, sends lines the main model is unsure of to any enabled language
packs, and rebuilds the layout you picked.

## Project layout

```
plugin.json              composite plugin (daemon + bar widget + settings)
DuxOcrService.qml        daemon: state, scans, IPC, installer, history, overlay
DuxOcrWidget.qml         bar icon + popout
DuxOcrSettings.qml       settings page
ui/                      the panel (OcrPanel, StartView, ScanView, ImagePeek,
                         LinesList, …), settings pieces and the DuxIcon mark
assets/                  logo and screenshots
install.sh               installer (venv, conversion, launcher)
backend/duxocr/          engine (ONNX detection/recognition, DB post-processing,
                         CTC), layout reconstruction, capture, history, server, CLI
tools/convert_models.py  safetensors → ONNX with verification
tests/                   synthetic test images + CER script
```

## License

Dux OCR is released under the [MIT License](LICENSE).

The PP-OCRv6 and PP-OCRv5 models are made by PaddlePaddle and licensed under
Apache-2.0. They are downloaded at install time and are not part of this
repository.
