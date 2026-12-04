"""Greedy CTC decoding with per-phone timing/confidence, and PER scoring."""
import numpy as np

from .phones import ID_TO_PHONE, broad

FRAME_S = 0.02


def greedy(logprobs):
    """logprobs: (T, V) log-softmax. Returns list of dicts phone/start/end/confidence."""
    ids = logprobs.argmax(-1)
    probs = np.exp(logprobs)
    out, last = [], 0
    for t, i in enumerate(ids):
        i = int(i)
        if i != 0 and i != last:
            out.append({"phone": ID_TO_PHONE[i], "id": i, "first": t, "last": t,
                        "confidence": float(probs[t, i])})
        elif i != 0 and i == last:
            out[-1]["last"] = t
            out[-1]["confidence"] = max(out[-1]["confidence"], float(probs[t, i]))
        last = i
    for o in out:
        o["start"] = round(o["first"] * FRAME_S, 3)
        o["end"] = round((o["last"] + 1) * FRAME_S + 0.005, 3)
    return out


def levenshtein(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def per(references, hypotheses):
    """Broad PER (DX->T) over paired lists of phone sequences."""
    errors = total = 0
    for ref, hyp in zip(references, hypotheses, strict=True):
        ref = [broad(p) for p in ref]
        hyp = [broad(p) for p in hyp]
        errors += levenshtein(ref, hyp)
        total += len(ref)
    return errors / max(total, 1)
