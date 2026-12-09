"""Turn detected text boxes into readable text.

Modes
-----
lines       one output line per visual row (boxes on the same row are joined)
paragraphs  rows are re-flowed into paragraphs (wrapped lines joined, hyphenation
            undone, blank line between paragraphs/blocks)
layout      keep the visual arrangement: indentation and horizontal gaps are
            reproduced with spaces, large vertical gaps with blank lines
            (good for tables, code and terminal output)
single      everything on one line

`columns=True` enables a recursive XY-cut that finds column gutters first, so
multi-column documents are read column by column instead of row by row.
"""

from __future__ import annotations

import re
import statistics
import unicodedata

from .engine import TextItem

_CJK_RANGES = (
    (0x1100, 0x11FF),
    (0x2E80, 0x9FFF),
    (0xA960, 0xA97F),
    (0xAC00, 0xD7FF),
    (0xF900, 0xFAFF),
    (0xFE30, 0xFE4F),
    (0xFF00, 0xFFEF),
    (0x20000, 0x2FA1F),
)
_SENTENCE_END = tuple(".!?:;。！？：；…\"'”’)")


def is_cjk(ch: str) -> bool:
    if not ch:
        return False
    cp = ord(ch)
    return any(a <= cp <= b for a, b in _CJK_RANGES)


def _median(vals, default=1.0):
    vals = [v for v in vals if v > 0]
    return statistics.median(vals) if vals else default


# --------------------------------------------------------------------- rows
def group_rows(items: list[TextItem]) -> list[list[TextItem]]:
    rows: list[dict] = []
    for it in sorted(items, key=lambda i: i.cy):
        h = it.height
        top, bot = it.cy - h / 2, it.cy + h / 2
        best, best_ov = None, 0.0
        for r in rows:
            ov = min(bot, r["bot"]) - max(top, r["top"])
            ratio = ov / max(1e-3, min(h, r["bot"] - r["top"]))
            if ratio >= 0.5 and ratio > best_ov:
                # refuse if it would horizontally overlap a member (= a different line)
                if any(min(it.x1, m.x1) - max(it.x0, m.x0) > 0.3 * min(it.x1 - it.x0, m.x1 - m.x0) for m in r["items"]):
                    continue
                best, best_ov = r, ratio
        if best is None:
            rows.append({"top": top, "bot": bot, "items": [it]})
        else:
            best["items"].append(it)
            n = len(best["items"])
            # running average keeps the row band stable on slightly rotated text
            best["top"] = best["top"] + (top - best["top"]) / n
            best["bot"] = best["bot"] + (bot - best["bot"]) / n
    rows.sort(key=lambda r: (r["top"] + r["bot"]) / 2)
    return [sorted(r["items"], key=lambda i: i.x0) for r in rows]


def _join_row(row: list[TextItem], char_w: float | None = None, base_x: float = 0.0) -> str:
    out = ""
    prev = None
    for it in row:
        if prev is None:
            if char_w:
                out = " " * max(0, int(round((it.x0 - base_x) / char_w)))
            out += it.text
        else:
            gap = it.x0 - prev.x1
            if char_w:
                n = max(1, int(round(gap / char_w)))
                out += " " * n + it.text
            elif is_cjk(prev.text[-1:]) and is_cjk(it.text[:1]) and gap < 1.2 * max(prev.height, it.height):
                out += it.text
            else:
                out += " " + it.text
        prev = it
    return out


# ------------------------------------------------------------------- XY-cut
def _bbox(it: TextItem):
    return it.x0, it.y0, it.x1, it.y1


def _gaps(intervals):
    """Merge [a, b] intervals and return gaps between merged runs as (start, end)."""
    iv = sorted(intervals)
    merged = []
    for a, b in iv:
        if merged and a <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b)
        else:
            merged.append([a, b])
    return [(merged[i][1], merged[i + 1][0]) for i in range(len(merged) - 1)]


def xycut(items: list[TextItem], depth: int = 0) -> list[list[TextItem]]:
    if len(items) <= 1 or depth > 16:
        return [items]
    mh = _median([i.height for i in items])

    # 1) vertical gutters -> columns (left to right)
    xg = [g for g in _gaps([(i.x0, i.x1) for i in items]) if g[1] - g[0] >= max(2.0 * mh, 24)]
    if xg:
        cuts = [(a + b) / 2 for a, b in xg]
        groups = [[] for _ in range(len(cuts) + 1)]
        for it in items:
            cx = (it.x0 + it.x1) / 2
            groups[sum(cx > c for c in cuts)].append(it)
        groups = [g for g in groups if g]
        # only accept the split if every column holds at least 2 rows of text, otherwise
        # this is probably a key/value row rather than real columns
        if len(groups) > 1 and all(len(group_rows(g)) >= 2 for g in groups):
            out = []
            for g in groups:
                out.extend(xycut(g, depth + 1))
            return out

    # 2) significant horizontal gaps -> blocks (top to bottom)
    yg_all = _gaps([(i.y0, i.y1) for i in items])
    if yg_all:
        typical = _median([b - a for a, b in yg_all], default=mh * 0.4)
        thr = max(0.8 * mh, 1.8 * typical)
        yg = [g for g in yg_all if g[1] - g[0] >= thr]
        if yg:
            cuts = [(a + b) / 2 for a, b in yg]
            groups = [[] for _ in range(len(cuts) + 1)]
            for it in items:
                cy = (it.y0 + it.y1) / 2
                groups[sum(cy > c for c in cuts)].append(it)
            groups = [g for g in groups if g]
            if len(groups) > 1:
                out = []
                for g in groups:
                    out.extend(xycut(g, depth + 1))
                return out
    return [items]


# ------------------------------------------------------------------ builders
def _paragraphs(rows: list[list[TextItem]]) -> list[str]:
    if not rows:
        return []
    mh = _median([i.height for r in rows for i in r])
    widths = [max(i.x1 for i in r) - min(i.x0 for i in r) for r in rows]
    maxw = max(widths) if widths else 1
    paras: list[str] = []
    cur = ""
    prev_bottom = None
    prev_w = 0.0
    prev_x0 = None
    for r, w in zip(rows, widths):
        text = _join_row(r)
        top = min(i.y0 for i in r)
        x0 = min(i.x0 for i in r)
        new_para = False
        if prev_bottom is not None:
            gap = top - prev_bottom
            if gap > 0.9 * mh:
                new_para = True
            elif cur.rstrip().endswith(_SENTENCE_END) and prev_w < 0.75 * maxw:
                new_para = True
            elif prev_x0 is not None and x0 - prev_x0 > 2.5 * mh:
                new_para = True  # strong indent
        if cur and new_para:
            paras.append(cur)
            cur = ""
        if not cur:
            cur = text
        elif cur.endswith("-") and len(cur) > 1 and cur[-2].isalpha() and text[:1].islower():
            cur = cur[:-1] + text
        elif is_cjk(cur[-1:]) and is_cjk(text[:1]):
            cur += text
        else:
            cur += " " + text
        prev_bottom = max(i.y1 for i in r)
        prev_w = w
        prev_x0 = x0
    if cur:
        paras.append(cur)
    return paras


def _layout(rows: list[list[TextItem]], all_items: list[TextItem]) -> list[str]:
    if not rows:
        return []
    widths = []
    for it in all_items:
        n = sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in it.text)
        if n:
            widths.append((it.x1 - it.x0) / n)
    char_w = max(2.0, _median(widths, default=8.0))
    base_x = min(i.x0 for i in all_items)
    mh = _median([i.height for i in all_items])
    out: list[str] = []
    prev_bottom = None
    for r in rows:
        top = min(i.y0 for i in r)
        if prev_bottom is not None:
            blank = int((top - prev_bottom) / (1.2 * mh))
            out.extend([""] * min(blank, 3))
        out.append(_join_row(r, char_w=char_w, base_x=base_x).rstrip())
        prev_bottom = max(i.y1 for i in r)
    return out


def build_text(items: list[TextItem], mode: str = "lines", columns: bool = False) -> str:
    if not items:
        return ""
    if mode == "layout":
        # spacing already encodes the columns; XY-cut would break alignment
        return "\n".join(_layout(group_rows(items), items))

    blocks = xycut(items) if columns else [items]
    if mode == "single":
        parts = []
        for b in blocks:
            for r in group_rows(b):
                parts.append(_join_row(r))
        return re.sub(r"\s+", " ", " ".join(parts)).strip()
    if mode == "paragraphs":
        paras = []
        for b in blocks:
            paras.extend(_paragraphs(group_rows(b)))
        return "\n\n".join(paras)
    # lines
    out = []
    for bi, b in enumerate(blocks):
        if bi and columns:
            out.append("")
        out.extend(_join_row(r) for r in group_rows(b))
    return "\n".join(out)
