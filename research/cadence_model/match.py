"""Prompt word match on NON-target phones (the target itself may be mispronounced).

Features: forced-alignment posteriors of non-target phones (mean/min P(correct among
alternatives)), free-decode agreement on non-target positions, extra decoded phones,
prompt likelihood with the target position left free vs the free path, and duration
plausibility. Positives: TRAIN-inner clips with their own prompt. Negatives: TRAIN-inner clips
with another clip's prompt (different words) and training-only nonspeech with practice prompts.

    python -m cadence_model.match MODEL OUT_DIR
"""
import argparse
import json
import math
from pathlib import Path
import random

import numpy as np

from .lexicon import align, pronunciations
from .phones import CONSONANTS, same_phone
from .score import free_decode, gop_features

FEATURES = ["nt_mean_post", "nt_min_post", "nt_free_agree", "extra_phones", "flex_gap", "log_frames_per_phone",
            "log_speech_frames_per_phone", "n_nontarget"]


def match_features(lp, canonical, targets):
    lp = np.asarray(lp, dtype=np.float32)
    T = lp.shape[0]
    n = len(canonical)
    targets = set(targets)
    nontarget = [i for i in range(n) if i not in targets] or list(range(n))
    feats, _, hyp = gop_features(lp, list(canonical), list(range(n)), [0] * n)
    post = np.array([math.exp(f["log_post_correct"]) for f in feats])
    free, _ = free_decode(lp, list(canonical))
    agree = np.mean([free[i]["label"] == "correct" for i in nontarget])
    pairs, _ = align(list(canonical), [h["phone"] for h in hyp])
    extra = sum(1 for ci, hi in pairs if ci is None)
    # prompt likelihood with each target position free: ll_can - log P(canonical at target)
    ll_can = feats[0]["ll_can_per_frame"] * T
    flex = ll_can - sum(feats[i]["log_post_correct"] for i in targets if i < n)
    greedy = feats[0]["greedy_per_frame"] * T
    speech = float((1 - np.exp(lp[:, 0])).sum())
    return [float(post[nontarget].mean()), float(post[nontarget].min()), float(agree), extra / n,
            float(np.clip((greedy - flex) / T, -5, 20)), math.log(T / n), math.log(speech / n + 1e-3),
            float(len(nontarget))]


def random_target(canonical, rng):
    cons = [i for i, p in enumerate(canonical) if p in CONSONANTS]
    return [rng.choice(cons)] if cons else []


def fit(pos, neg):
    from sklearn.linear_model import LogisticRegression
    X = np.asarray(pos + neg, float)
    y = np.array([1] * len(pos) + [0] * len(neg))
    mean, scale = X.mean(0), X.std(0) + 1e-9
    m = LogisticRegression(C=1.0, max_iter=3000, class_weight="balanced").fit((X - mean) / scale, y)
    return {"coef": m.coef_[0].tolist(), "bias": float(m.intercept_[0]), "mean": mean.tolist(),
            "scale": scale.tolist(), "features": FEATURES}


def score(w, X):
    X = np.atleast_2d(np.asarray(X, float))
    z = w["bias"] + ((X - np.asarray(w["mean"])) / np.asarray(w["scale"])) @ np.asarray(w["coef"])
    return 1 / (1 + np.exp(-z))


def shuffled(prompts, words, rng):
    """For each item, another item's prompt whose word differs and whose phones differ (edit > 1)."""
    out = []
    for i in range(len(prompts)):
        for _ in range(50):
            j = rng.randrange(len(prompts))
            if words[j] != words[i] and align(prompts[i], prompts[j])[1] > 1.0:
                out.append(j)
                break
        else:
            out.append(None)
    return out


def load_lp(path):
    with np.load(path) as d:
        return {k.replace("__", ":"): d[k].astype(np.float32) for k in d.files}


def jibo_items(split, lp_path, max_phones=12):
    from .jibo import load_manifest
    from .infer import CACHE
    rows = [r for r in load_manifest(CACHE / f"{split}.jsonl")
            if r.get("canonical") and len(r["canonical"]) <= max_phones
            and any(p in CONSONANTS for p in r["canonical"])]
    lps = load_lp(lp_path)
    return [(lps[r["id"]], r["canonical"], " ".join(r["words"]), r["speaker"]) for r in rows]


def main():
    from .gates import nonspeech_training, practice_prompts, esc_clips
    from .infer import load_models, logprobs
    from .ultrasuite import read_segment, ssd_rows
    ap = argparse.ArgumentParser()
    ap.add_argument("model"); ap.add_argument("evaldir", type=Path); ap.add_argument("out", type=Path)
    ap.add_argument("--max-pass", type=float, default=0.01)
    ap.add_argument("--cal-lp", type=Path, help="phase 2: also fit on CAL single words (true prompt vs another "
                                                "CAL word's prompt); LP must come from MODEL")
    a = ap.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    rng = random.Random(5)
    prompts = practice_prompts()
    models = load_models(a.model)

    def build(items):
        pos, neg = [], []
        ps = [c for _, c, _, _ in items]; ws = [w for _, _, w, _ in items]
        sh = shuffled(ps, ws, rng)
        for (lp, c, w, s), j in zip(items, sh):
            pos.append(match_features(lp, c, random_target(c, rng)))
            if j is not None:
                neg.append(match_features(lp, ps[j], random_target(ps[j], rng)))
        return pos, neg

    def prompt_for_noise():
        word = prompts[rng.randrange(len(prompts))]
        c = list(pronunciations(word)[0])
        return c, random_target(c, rng)

    inner = jibo_items("inner", a.evaldir / "inner-clean.npz")
    pos, neg = build(inner)
    if a.cal_lp:
        from .p2eval import eval_targets
        from .talkbank import load_cache
        cal_rows, _ = load_cache("cal")
        cal_lps = load_lp(a.cal_lp)
        cal_items, cal_targets = [], []
        for r in cal_rows:
            pron, tg = eval_targets(r)
            if tg:
                cal_items.append((cal_lps[r["id"]], pron, r["word"], r["speaker"]))
                cal_targets.append([j for _, j in tg])
        ps = [c for _, c, _, _ in cal_items]; ws = [w for _, _, w, _ in cal_items]
        sh = shuffled(ps, ws, rng)
        n0 = len(pos)
        for (lp, c, w, s_), tg, j in zip(cal_items, cal_targets, sh):
            pos.append(match_features(lp, c, [rng.choice(tg)]))
            if j is not None:
                neg.append(match_features(lp, ps[j], [rng.choice(cal_targets[j])]))
        print("cal match pairs", len(pos) - n0, flush=True)
    ns = logprobs(models, nonspeech_training(rng))
    neg_ns = []
    for lp in ns:
        c, t = prompt_for_noise()
        neg_ns.append(match_features(lp, c, t))
    w = fit(pos, neg + neg_ns)
    s_neg = score(w, neg + neg_ns)
    thr = float(np.quantile(s_neg, 1 - a.max_pass))
    w["threshold"] = thr
    report = {"threshold": thr, "inner": {"pos": len(pos), "true_reject": float(np.mean(score(w, pos) < thr)),
                                          "shuffled_pass": float(np.mean(score(w, neg) >= thr)),
                                          "nonspeech_pass": float(np.mean(score(w, neg_ns) >= thr))}}
    dev = jibo_items("dev", a.evaldir / "dev-clean.npz")
    pos_d, neg_d = build(dev)
    report["dev"] = {"pos": len(pos_d), "neg": len(neg_d), "true_reject": float(np.mean(score(w, pos_d) < thr)),
                     "shuffled_pass": float(np.mean(score(w, neg_d) >= thr))}
    ssd = ssd_rows()
    lps = logprobs(models, [read_segment(r["audio"], r["start"], r["end"]) for r in ssd])
    items = [(lp, r["pron"], r["word"], r["speaker"]) for r, lp in zip(ssd, lps)]
    ps = [r["pron"] for r in ssd]; ws = [r["word"] for r in ssd]
    sh = shuffled(ps, ws, rng)
    pos_s = [match_features(lp, r["pron"], [r["target_index"]]) for r, lp in zip(ssd, lps)]
    neg_s = []
    for (lp, _, _, _), j in zip(items, sh):
        if j is not None:
            neg_s.append(match_features(lp, ssd[j]["pron"], [ssd[j]["target_index"]]))
    lab = np.array([r["label"] for r in ssd])
    sp = score(w, pos_s)
    report["ssd"] = {"pos": len(pos_s), "neg": len(neg_s), "true_reject": float(np.mean(sp < thr)),
                     "true_reject_correct_items": float(np.mean(sp[lab == "correct"] < thr)),
                     "true_reject_error_items": float(np.mean(sp[lab == "error"] < thr)),
                     "shuffled_pass": float(np.mean(score(w, neg_s) >= thr))}
    esc = esc_clips()
    lps_e = logprobs(models, [x for _, x in esc])
    neg_e = []
    for lp in lps_e:
        c, t = prompt_for_noise()
        neg_e.append(match_features(lp, c, t))
    report["esc50"] = {"n": len(neg_e), "pass": float(np.mean(score(w, neg_e) >= thr))}
    (a.out / "word_match.json").write_text(json.dumps(w, indent=2) + "\n")
    (a.out / "match-report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=1))


if __name__ == "__main__":
    main()
