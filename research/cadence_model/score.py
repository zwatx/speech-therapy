"""Prompt-aware scoring from CTC log-posteriors.

* ``free_decode``: greedy decode, then edit-align canonical vs decoded phones.
* ``forced_align``: CTC Viterbi alignment of the canonical sequence (phone timing).
* ``gop_features``: per-target CTC likelihood ratios of the canonical sequence vs every
  single-phone substitution and the deletion of that target (alignment-free GOP), plus
  frame-level LPP features on the forced-aligned segment.
"""
import numpy as np
import torch
import torch.nn.functional as F

from .decode import FRAME_S, greedy
from .lexicon import align, target_labels
from .phones import PHONES, PHONE_TO_ID, ID_TO_PHONE, CONSONANTS, VOWELS, same_phone

EQUIV = {"T": ("DX",), "D": ("DX",), "R": ("ER",)}
FLAP_LEFT = frozenset(VOWELS) | {"ER", "R"}
FLAP_RIGHT = frozenset(VOWELS) | {"ER"}


def flap_context(canonical, i):
    """T between a vowel (or R/ER) and a vowel/ER, where American English flaps it ("theater",
    "water"). Phase-4 bundles with ``flap_t_equiv`` count a D heard there as the T (the TalkBank
    truth labels already count intervocalic t->d as correct)."""
    return (canonical[i] == "T" and 0 < i < len(canonical) - 1 and canonical[i - 1] in FLAP_LEFT
            and canonical[i + 1] in FLAP_RIGHT)


DENTAL = {"TH": "DH", "DH": "TH"}


def equivalents(canonical, i, flap=False, voicing=False):
    """Phones counted as the canonical target. ``voicing`` (phase-4 option ``dental_voicing_equiv``)
    accepts the other voicing of the dental fricative (TH <-> DH): same tongue placement, which is
    what the app teaches for both "TH" sounds."""
    eq = EQUIV.get(canonical[i], ())
    if flap and flap_context(canonical, i):
        eq = eq + ("D",)
    if voicing and canonical[i] in DENTAL:
        eq = eq + (DENTAL[canonical[i]],)
    return eq


def free_decode(lp, canonical, flap=False, voicing=False):
    hyp = greedy(lp)
    phones = [h["phone"] for h in hyp]
    pairs, _ = align(canonical, phones)
    out = [None] * len(canonical)
    for ci, hi in pairs:
        if ci is None:
            continue
        if hi is None:
            out[ci] = {"label": "deletion", "heard": None, "confidence": None}
        else:
            h = hyp[hi]
            ok = same_phone(canonical[ci], h["phone"]) or (
                flap and flap_context(canonical, ci) and h["phone"] == "D") or (
                voicing and DENTAL.get(canonical[ci]) == h["phone"])
            out[ci] = {"label": "correct" if ok else "substitution", "heard": h["phone"],
                       "confidence": h["confidence"], "start": h["start"], "end": h["end"]}
    return out, hyp


def forced_align(lp, canonical):
    """Viterbi CTC alignment. Returns list of (first_frame, last_frame) per canonical phone."""
    T = lp.shape[0]
    labels = [PHONE_TO_ID[p] for p in canonical]
    S = 2 * len(labels) + 1
    ext = np.zeros(S, dtype=np.int64)
    ext[1::2] = labels
    skip = np.zeros(S, dtype=bool)
    for s in range(3, S, 2):
        skip[s] = ext[s] != ext[s - 2]
    neg = -1e30
    score = np.full(S, neg)
    score[0] = lp[0, 0]
    if S > 1:
        score[1] = lp[0, ext[1]]
    back = np.zeros((T, S), dtype=np.int8)
    for t in range(1, T):
        stay = score
        step = np.concatenate([[neg], score[:-1]])
        jump = np.concatenate([[neg, neg], score[:-2]])
        jump = np.where(skip, jump, neg)
        stacked = np.stack([stay, step, jump])
        choice = stacked.argmax(0)
        score = stacked[choice, np.arange(S)] + lp[t, ext]
        back[t] = choice
    s = S - 1 if S == 1 or score[S - 1] >= score[S - 2] else S - 2
    path = np.zeros(T, dtype=np.int64)
    for t in range(T - 1, -1, -1):
        path[t] = s
        s = int(s) - int(back[t, s])
    spans = [None] * len(labels)
    for t, s in enumerate(path):
        if s % 2 == 1:
            k = s // 2
            spans[k] = (t, t) if spans[k] is None else (spans[k][0], t)
    # Phones the path could not visit (T too short) get a zero-width span at the nearest frame.
    for k in range(len(spans)):
        if spans[k] is None:
            prev = spans[k - 1][1] if k and spans[k - 1] else 0
            spans[k] = (prev, prev)
    return spans, float(max(score[-1], score[-2] if S > 1 else neg))


def widen(spans, T, lead=4, tail=6):
    """CTC spikes are 1-2 frames; widen each phone to midpoints between neighbouring spikes."""
    out = []
    for k, (a, b) in enumerate(spans):
        start = (spans[k - 1][1] + a + 1) // 2 if k else max(0, a - lead)
        end = (b + spans[k + 1][0]) // 2 if k + 1 < len(spans) else min(T - 1, b + tail)
        out.append((min(start, a), max(end, b)))
    return out


def ctc_ll(lp_t, sequences):
    """Log-likelihood of each label sequence under the CTC posteriors (T,V tensor)."""
    T = lp_t.shape[0]
    B = len(sequences)
    targets = torch.tensor([PHONE_TO_ID[p] for seq in sequences for p in seq], dtype=torch.long)
    tlen = torch.tensor([len(s) for s in sequences], dtype=torch.long)
    lp_b = lp_t[:, None, :].expand(T, B, lp_t.shape[1])
    loss = F.ctc_loss(lp_b, targets, torch.full((B,), T, dtype=torch.long), tlen, blank=0,
                      reduction="none", zero_infinity=False)
    return -loss.numpy()


def logsumexp(values):
    values = np.asarray(values, dtype=np.float64)
    m = values.max()
    if not np.isfinite(m):
        return m
    return m + np.log(np.exp(values - m).sum())


ALTS = PHONES  # 40 tokens incl. DX


def gop_features(lp, canonical, indices, owners=None, flap=False, voicing=False):
    """Return per-target feature dicts for canonical positions ``indices``."""
    lp = np.asarray(lp, dtype=np.float32)
    lp_t = torch.from_numpy(lp)
    T = lp.shape[0]
    spans, viterbi = forced_align(lp, canonical)
    wide = widen(spans, lp.shape[0])
    seqs = [list(canonical)]
    plan = []
    for i in indices:
        start = len(seqs)
        for a in ALTS:
            if a == canonical[i]:
                continue
            seqs.append(canonical[:i] + [a] + canonical[i + 1:])
        seqs.append(canonical[:i] + canonical[i + 1:] or ["AH"])  # deletion (guard empty)
        plan.append((i, start, len(seqs)))
    lls = ctc_ll(lp_t, seqs)
    ll_can = lls[0]
    probs = np.exp(lp)
    greedy_path = float(lp.max(-1).sum())
    hyp = greedy(lp)
    hyp_phones = [h["phone"] for h in hyp]
    _, dist = align(canonical, hyp_phones)
    utt = {"ll_can_per_frame": ll_can / T, "greedy_per_frame": greedy_path / T,
           "match_gap": (greedy_path - ll_can) / T, "norm_edit": dist / max(len(canonical), 1),
           "frames": T, "n_phones": len(canonical)}
    feats = []
    for i, a0, a1 in plan:
        c = canonical[i]
        alts = [a for a in ALTS if a != c]
        sub_ll = dict(zip(alts, lls[a0:a1 - 1]))
        del_ll = lls[a1 - 1] if len(canonical) > 1 else -1e9
        equiv = equivalents(canonical, i, flap, voicing)
        can_eff = logsumexp([ll_can] + [sub_ll[e] for e in equiv])
        competitors = {a: v for a, v in sub_ll.items() if a not in equiv}
        competitors["<del>"] = del_ll
        names = list(competitors)
        vals = np.array([competitors[n] for n in names])
        total = logsumexp(np.concatenate([[can_eff], vals]))
        best = int(vals.argmax())
        alt_post = np.exp(vals - logsumexp(vals))
        f0, f1 = spans[i]
        seg = probs[max(0, f0 - 1):min(T, f1 + 2)]
        cid = PHONE_TO_ID[c]
        comp_ids = [k for k in range(1, len(PHONES) + 1) if k != cid and ID_TO_PHONE[k] not in equiv]
        lpp = float(np.mean(lp[f0:f1 + 1, cid]))
        word_pos = None
        if owners is not None:
            w = owners[i]
            first = i == 0 or owners[i - 1] != w
            last = i == len(canonical) - 1 or owners[i + 1] != w
            word_pos = "initial" if first else "final" if last else "medial"
            cluster = ((not first and canonical[i - 1] in CONSONANTS)
                       or (not last and canonical[i + 1] in CONSONANTS))
        else:
            cluster = ((i > 0 and canonical[i - 1] in CONSONANTS)
                       or (i + 1 < len(canonical) and canonical[i + 1] in CONSONANTS))
        feats.append({
            "index": i, "phone": c,
            "log_post_correct": float(can_eff - total),
            "gop_sub": float(can_eff - max(v for n, v in competitors.items() if n != "<del>")),
            "gop_del": float(can_eff - del_ll),
            "best_alt": names[best], "best_alt_share": float(alt_post[best]),
            "best_alt_gap": float(vals[best] - can_eff),
            "lpp": lpp, "max_post": float(seg[:, cid].max()) if len(seg) else 0.0,
            "max_comp_post": float(seg[:, comp_ids].max()) if len(seg) else 0.0,
            "seg_frames": int(f1 - f0 + 1), "start": round(wide[i][0] * FRAME_S, 3),
            "end": round((wide[i][1] + 1) * FRAME_S, 3), "word_pos": word_pos, "cluster": bool(cluster),
            **utt,
        })
    return feats, spans, hyp
