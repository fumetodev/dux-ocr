#!/usr/bin/env python3
"""Character error rate between ground truth and OCR output (whitespace-normalised)."""
import sys, re, unicodedata

def norm(s: str) -> str:
    s = unicodedata.normalize("NFC", s)
    return re.sub(r"\s+", " ", s).strip()

def lev(a: str, b: str) -> int:
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]

def cer(truth: str, hyp: str) -> float:
    t, h = norm(truth), norm(hyp)
    return lev(t, h) / max(1, len(t))

if __name__ == "__main__":
    truth = open(sys.argv[1], encoding="utf-8").read()
    hyp = open(sys.argv[2], encoding="utf-8").read() if len(sys.argv) > 2 else sys.stdin.read()
    print(f"{cer(truth, hyp) * 100:.1f}")
