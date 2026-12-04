"""Calibrate quality/speech/word-match gates on TRAIN-inner, report on DEV and ESC-50.

    python -m cadence_model.gates MODEL OUT_DIR [--dev-views clean,DLIVING-10,PCAFETER-10]
"""
import argparse
import glob
import json
import math
from pathlib import Path
import random

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

from .augment import eval_view
from .infer import DEV_LOOKS, load_models, logprobs, split_data
from .lexicon import pronunciations
from .augment import load_noise, mix_at_snr, noise_segment
from .quality import signal_quality, speech_evidence, speech_features, utterance_ll, match_features

TRAIN_NOISES = ("DKITCHEN", "DWASHING", "NFIELD", "OOFFICE", "STRAFFIC", "TBUS")


def nonspeech_training(rng, n=600):
    """Nonspeech negatives from training-only DEMAND environments, white/pink noise, near-silence."""
    np_rng = np.random.default_rng(5)
    pools = {name: load_noise(name, channels=range(1, 5)) for name in TRAIN_NOISES}
    out = []
    for k in range(n):
        length = int(np_rng.uniform(0.5, 5.0) * 16000)
        kind = k % 8
        if kind < 6:
            x = noise_segment(pools[TRAIN_NOISES[kind]], length, np_rng)
        elif kind == 6:
            x = np_rng.standard_normal(length).astype(np.float32)
        else:
            x = np.cumsum(np_rng.standard_normal(length)).astype(np.float32)
            x -= np.convolve(x, np.ones(400) / 400, mode="same")
        x = x / (np.abs(x).max() + 1e-9) * float(10 ** (np_rng.uniform(-40, -3) / 20))
        out.append(x.astype(np.float32))
    return out

REPO = Path(__file__).resolve().parents[2]
ESC_DIRS = [REPO / "research/audio-head/outputs/nonspeech-robustness-20260929/v1/acquisition/original",
            REPO / "research/audio-head/outputs/multiphone-20260927/environment-v1/pcm16"]
WORDS = REPO / "docs/content/practice-library-words.txt"

SIGNAL = {"min_duration_s": 0.25, "max_duration_s": 15.0, "max_clip_fraction": 0.002,
          "min_level_dbfs": -45.0, "min_snr_db": 3.0}


def practice_prompts():
    words = []
    for line in WORDS.read_text().splitlines():
        if line.startswith("#"):
            continue
        words += [w for w in line.split() if pronunciations(w)]
    return sorted(set(words))


def esc_clips():
    out = []
    for d in ESC_DIRS:
        for f in sorted(glob.glob(str(d / "*.wav"))):
            rate, x = wavfile.read(f)
            x = x.astype(np.float32) / (32768 if x.dtype == np.int16 else 1)
            if x.ndim > 1:
                x = x.mean(1)
            if rate != 16000:
                g = math.gcd(rate, 16000)
                x = resample_poly(x, 16000 // g, rate // g).astype(np.float32)
            out.append((Path(f).name, x))
    seen, uniq = set(), []
    for name, x in out:
        if name not in seen:
            seen.add(name); uniq.append((name, x))
    return uniq


def fit_logistic(pos, neg):
    from sklearn.linear_model import LogisticRegression
    X = np.asarray(pos + neg, dtype=np.float64)
    y = np.array([1] * len(pos) + [0] * len(neg))
    mean, scale = X.mean(0), X.std(0) + 1e-9
    m = LogisticRegression(C=1.0, max_iter=2000).fit((X - mean) / scale, y)
    return {"coef": m.coef_[0].tolist(), "bias": float(m.intercept_[0]), "mean": mean.tolist(),
            "scale": scale.tolist()}


def score(w, feats):
    z = w["bias"] + (np.asarray(feats) - w["mean"]) / w["scale"] @ np.asarray(w["coef"])
    return 1 / (1 + np.exp(-z))


def mismatched(rows, rng):
    """Pair each clip with another clip's prompt that shares no word."""
    out = []
    for r in rows:
        for _ in range(20):
            o = rows[rng.randrange(len(rows))]
            if not set(o["words"]) & set(r["words"]):
                out.append(o["canonical"])
                break
        else:
            out.append(None)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("out", type=Path)
    ap.add_argument("--dev-views", default="clean,DLIVING-10,PCAFETER-10")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    models = load_models(args.model)
    rng = random.Random(11)
    report = {"model": args.model}

    def run(split, view):
        rows, audio = split_data(split)
        rows = [r for r in rows if r.get("canonical")]
        xs = [eval_view(audio[r["id"]], r["id"], view) for r in rows]
        return rows, xs, logprobs(models, xs)

    rows, xs, lps = run("inner", "clean")
    ev = [speech_evidence(lp) for lp in lps]
    frames = np.array([e["speech_frames"] for e in ev])
    min_frames = float(np.percentile(frames, 0.5))
    # Speech-presence classifier: inner clean + inner with training noise vs training-noise negatives.
    np_rng = np.random.default_rng(3)
    kitchen = load_noise("DKITCHEN")
    noisy = [mix_at_snr(x, noise_segment(kitchen, len(x), np_rng), np_rng.uniform(0, 15)) for x in xs]
    pos_s = [speech_features(lp) for lp in lps] + [speech_features(lp) for lp in logprobs(models, noisy)]
    ns_lps = logprobs(models, nonspeech_training(rng))
    neg_s = [speech_features(lp) for lp in ns_lps]
    sw = fit_logistic(pos_s, neg_s)
    s_clean = score(sw, pos_s[:len(lps)])
    speech_threshold = float(min(0.5, np.percentile(s_clean, 1)))
    wrong = mismatched(rows, rng)
    pos = [match_features(utterance_ll(lp, r["canonical"])[0], r["canonical"], utterance_ll(lp, r["canonical"])[1])
           for r, lp in zip(rows, lps)]
    neg = [match_features(utterance_ll(lp, c)[0], c, utterance_ll(lp, c)[1])
           for c, lp in zip(wrong, lps) if c]
    prompts = practice_prompts()
    for lp in ns_lps:  # nonspeech paired with practice prompts are also non-matches
        c = list(pronunciations(prompts[rng.randrange(len(prompts))])[0])
        u, h = utterance_ll(lp, c)
        neg.append(match_features(u, c, h))
    w = fit_logistic(pos, neg)
    s_pos = score(w, pos)
    threshold = float(np.percentile(s_pos, 3))  # ~3% false rejection on inner true prompts
    gates = {"signal": SIGNAL, "speech": {"min_speech_frames": round(min_frames, 3), "min_phones": 1,
                                          **sw, "threshold": speech_threshold},
             "word_match": {**w, "threshold": threshold,
                            "features": ["match_gap", "norm_edit", "ll_can_per_frame", "len_ratio",
                                         "hyp_conf"]}}
    (args.out / "gates.json").write_text(json.dumps(gates, indent=2) + "\n")
    report["inner"] = {"clips": len(rows), "speech_frames_p0.5": min_frames,
                       "speech_threshold": speech_threshold,
                       "speech_train_neg_accept": float(np.mean(score(sw, neg_s) >= speech_threshold)),
                       "speech_noisy_pos_reject": float(np.mean(score(sw, pos_s[len(lps):]) < speech_threshold)),
                       "match_true_reject": float(np.mean(s_pos < threshold)),
                       "match_wrong_accept": float(np.mean(score(w, neg) >= threshold))}

    def judge(x, lp, canonical):
        sq = signal_quality(x)
        e = speech_evidence(lp)
        reason = None
        if sq["duration_s"] < SIGNAL["min_duration_s"]:
            reason = "too_short"
        elif sq["duration_s"] > SIGNAL["max_duration_s"]:
            reason = "too_long"
        elif sq["clip_fraction"] > SIGNAL["max_clip_fraction"]:
            reason = "clipped"
        elif sq["level_dbfs"] < SIGNAL["min_level_dbfs"]:
            reason = "too_quiet"
        elif score(sw, [speech_features(lp)])[0] < speech_threshold:
            reason = "no_speech"
        elif sq["snr_db"] < SIGNAL["min_snr_db"]:
            reason = "noisy"
        u, hyp = utterance_ll(lp, canonical)
        m = float(score(w, [match_features(u, canonical, hyp)])[0])
        return reason, m >= threshold

    for view in args.dev_views.split(","):
        with DEV_LOOKS.open("a") as f:
            f.write(json.dumps({"model": args.model, "view": view, "purpose": "gates report"}) + "\n")
        rows, xs, lps = run("dev", view)
        wrong = mismatched(rows, rng)
        res = [judge(x, lp, r["canonical"]) for r, x, lp in zip(rows, xs, lps)]
        res_wrong = [judge(x, lp, c) for c, x, lp in zip(wrong, xs, lps) if c]
        reasons = {}
        for reason, _ in res:
            reasons[str(reason)] = reasons.get(str(reason), 0) + 1
        report[f"dev-{view}"] = {
            "clips": len(rows), "unusable_rate": float(np.mean([r is not None for r, _ in res])),
            "reasons": reasons,
            "true_prompt_rejected_rate": float(np.mean([r is not None or not m for r, m in res])),
            "wrong_prompt_accepted_rate": float(np.mean([r is None and m for r, m in res_wrong])),
        }
        print(view, report[f"dev-{view}"], flush=True)
    esc = esc_clips()
    lps = logprobs(models, [x for _, x in esc])
    res = []
    for (name, x), lp in zip(esc, lps):
        word = prompts[rng.randrange(len(prompts))]
        canonical = list(pronunciations(word)[0])
        reason, m = judge(x, lp, canonical)
        res.append({"clip": name, "prompt": word, "reason": reason, "matched": bool(m)})
    report["esc50"] = {"clips": len(res),
                       "admitted_rate": float(np.mean([r["reason"] is None and r["matched"] for r in res])),
                       "usable_rate": float(np.mean([r["reason"] is None for r in res])),
                       "matched_given_usable": float(np.mean([r["matched"] for r in res if r["reason"] is None]))
                       if any(r["reason"] is None for r in res) else None,
                       "reasons": {str(k): sum(1 for r in res if r["reason"] == k)
                                   for k in {r["reason"] for r in res}}}
    (args.out / "esc50-detail.json").write_text(json.dumps(res, indent=1))
    print("esc", report["esc50"])
    (args.out / "gates-report.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
