"""Recording quality gates and prompt word-match checks.

Signal gates (no model): duration, level, clipping, SNR estimate.
Model gates: speech presence = expected count of non-blank frames (sum of 1-P(blank))
and decoded phone count; word match = logistic score on CTC prompt likelihood vs the
free (greedy) path and the edit distance between prompt and decoded phones.
Thresholds live in a gates JSON written by ``cadence_model.gates``.
"""
import math

import numpy as np

from .decode import greedy
from .lexicon import align

FRAME = 400  # 25 ms
HOP = 160


def frame_rms_db(x):
    if len(x) < FRAME:
        x = np.pad(x, (0, FRAME - len(x)))
    n = 1 + (len(x) - FRAME) // HOP
    idx = np.arange(FRAME)[None, :] + HOP * np.arange(n)[:, None]
    rms = np.sqrt(np.mean(x[idx].astype(np.float64) ** 2, axis=1) + 1e-12)
    return 20 * np.log10(rms + 1e-12)


def signal_quality(x):
    db = frame_rms_db(x)
    peak_level = float(np.percentile(db, 95))
    floor = float(np.percentile(db, 10))
    clip_frac = float(np.mean(np.abs(x) >= 0.999))
    return {"duration_s": round(len(x) / 16000, 3), "level_dbfs": round(peak_level, 1),
            "snr_db": round(peak_level - floor, 1), "clip_fraction": round(clip_frac, 5)}


def speech_evidence(lp):
    probs = np.exp(lp)
    nonblank = 1 - probs[:, 0]
    hyp = greedy(lp)
    return {"speech_frames": float(nonblank.sum()), "decoded_phones": len(hyp),
            "max_nonblank": float(nonblank.max()) if len(nonblank) else 0.0}


def speech_features(lp):
    """Features for the speech-presence classifier (frame posteriors only)."""
    probs = np.exp(lp)
    nonblank = 1 - probs[:, 0]
    hyp = greedy(lp)
    conf = [h["confidence"] for h in hyp]
    ent = -(probs * lp).sum(-1)
    return [math.log1p(float(nonblank.sum())), float(len(hyp)), float(np.mean(conf)) if conf else 0.0,
            float(np.mean(nonblank > 0.5)), float(np.mean(ent)), float(nonblank.max()) if len(nonblank) else 0.0]


def match_features(feat_utt, canonical, hyp_phones):
    """feat_utt: utterance fields from gop_features (match_gap, norm_edit, ...)."""
    return [feat_utt["match_gap"], feat_utt["norm_edit"], feat_utt["ll_can_per_frame"],
            len(hyp_phones) / max(len(canonical), 1), feat_utt.get("hyp_conf", 0.0)]


def match_score(weights, feats):
    z = weights["bias"] + float(np.dot(weights["coef"], (np.asarray(feats) - weights["mean"]) / weights["scale"]))
    return 1 / (1 + np.exp(-z))


def utterance_ll(lp, canonical):
    """Prompt log-likelihood per frame, greedy path per frame, and normalized edit distance."""
    import torch
    from .score import ctc_ll
    T = lp.shape[0]
    ll = float(ctc_ll(torch.from_numpy(np.asarray(lp, dtype=np.float32)), [list(canonical)])[0])
    if not np.isfinite(ll):  # prompt cannot fit in the available frames
        ll = -50.0 * T
    gp = float(lp.max(-1).sum())
    decoded = greedy(lp)
    hyp = [h["phone"] for h in decoded]
    _, dist = align(canonical, hyp)
    return {"ll_can_per_frame": ll / T, "greedy_per_frame": gp / T, "match_gap": (gp - ll) / T,
            "norm_edit": dist / max(len(canonical), 1),
            "hyp_conf": float(np.mean([h["confidence"] for h in decoded])) if decoded else 0.0}, hyp


def assess(x, lp, gates):
    """Return the contract ``quality`` dict (without word match)."""
    sq = signal_quality(x)
    ev = speech_evidence(lp) if lp is not None else {"speech_frames": 0, "decoded_phones": 0}
    g = gates["signal"]
    reason = None
    speech = ev["speech_frames"] >= gates["speech"]["min_speech_frames"] and \
        ev["decoded_phones"] >= gates["speech"]["min_phones"]
    if sq["duration_s"] < g["min_duration_s"]:
        reason = "too_short"
    elif sq["duration_s"] > g["max_duration_s"]:
        reason = "too_long"
    elif sq["clip_fraction"] > g["max_clip_fraction"]:
        reason = "clipped"
    elif sq["level_dbfs"] < g["min_level_dbfs"]:
        reason = "too_quiet"
    elif not speech:
        reason = "no_speech"
    elif sq["snr_db"] < g["min_snr_db"]:
        reason = "noisy"
    return {"duration_s": sq["duration_s"], "speech_detected": bool(speech),
            "too_quiet": sq["level_dbfs"] < g["min_level_dbfs"],
            "clipped": sq["clip_fraction"] > g["max_clip_fraction"], "snr_db": sq["snr_db"],
            "usable": reason is None, "reason": reason}, ev
