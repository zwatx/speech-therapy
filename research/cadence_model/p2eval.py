"""Phase-2 evaluation on the TalkBank caches (CAL / TEST / GFTA).

    python -m cadence_model.p2eval lp MODEL CACHE OUT.npz        # batched log-posteriors
    python -m cadence_model.p2eval per LP.npz CACHE OUT.json       # actual-phone PER
    python -m cadence_model.p2eval feats LP.npz CACHE OUT.jsonl    # per-target scorer features + truth
    python -m cadence_model.p2eval e2e BUNDLE LP.npz CACHE OUT_DIR [--shuffle]

``e2e`` sends one request per target consonant through ``Analyzer.analyze`` (request parsing,
signal gates, speech gate, non-target word match, scorer, thresholds, named patterns) exactly as
the HTTP service does; only the recognizer forward pass is precomputed in batches (``lp``) for
speed. LP.npz must come from the bundle's own checkpoint. Truth verdicts pass through
``labels.truth`` (label-audit fixes).
"""
import argparse
from collections import Counter, defaultdict
import io
import json
import math
from multiprocessing import Pool
from pathlib import Path
import random

import numpy as np
from scipy.io import wavfile

from .decode import per, greedy
from .phones import CONSONANTS, ID_TO_PHONE, same_phone
from .talkbank import load_cache

ERR = ("substitution", "omission", "distortion")
GROUPS = {"velar": ("K", "G", "NG"), "rhotic": ("R",), "lateral": ("L",), "alveolar_sibilant": ("S", "Z"),
          "postalveolar": ("SH", "ZH", "CH", "JH"), "dental_fricative": ("TH", "DH"),
          "labiodental": ("F", "V"), "stop": ("P", "B", "T", "D"), "nasal": ("M", "N"),
          "glide": ("W", "Y"), "glottal": ("HH",)}


def group_of(phone):
    return next((g for g, ps in GROUPS.items() if phone in ps), None)


def eval_targets(r):
    """Normalized request pronunciation and the evaluable targets [(target, new_index)] of a row."""
    from .labels import normalize, usable
    if not usable(r):
        return None, []
    pron, index = normalize(r)
    out = []
    for t in r["targets"]:
        j = index.get(t["index"])
        if t["expected"] in CONSONANTS and j is not None and pron[j] == t["expected"]:
            out.append((t, j))
    return pron, out


def quantize(x):
    """Exactly what the service decodes from a PCM16 WAV upload."""
    return (np.clip(x, -1, 1) * 32767).astype(np.int16).astype(np.float32) / 32768


def wav_bytes(x):
    buf = io.BytesIO()
    wavfile.write(buf, 16000, (np.clip(x, -1, 1) * 32767).astype(np.int16))
    return buf.getvalue()


def load_lp(path):
    with np.load(path) as d:
        return {k.replace("__", ":"): d[k].astype(np.float32) for k in d.files}


def cmd_lp(model, cache, out):
    from .infer import load_models, logprobs
    rows, audio = load_cache(cache)
    models = load_models(model)
    ids = [r["id"] for r in rows]
    lps = logprobs(models, [quantize(audio[i]) for i in ids])
    np.savez_compressed(out, **{i.replace(":", "__"): lp.astype(np.float16) for i, lp in zip(ids, lps)})
    print("saved", out, len(ids))


def greedy_phones(lp):
    return [h["phone"] for h in greedy(lp)]


def cmd_per(lp_path, cache, out):
    rows, _ = load_cache(cache)
    lps = load_lp(lp_path)
    res = {}
    for corpus in sorted({r["corpus"] for r in rows}) + ["all"]:
        sel = [r for r in rows if r.get("actual_phones") and (corpus == "all" or r["corpus"] == corpus)]
        refs = [r["actual_phones"] for r in sel]
        hyps = [greedy_phones(lps[r["id"]]) for r in sel]
        res[corpus] = {"words": len(sel), "actual_per": round(per(refs, hyps), 4),
                       "target_per": round(per([eval_targets(r)[0] or r["pronunciation"] for r in sel], hyps), 4)}
    Path(out).write_text(json.dumps(res, indent=2) + "\n")
    print(json.dumps(res))


def cmd_feats(lp_path, cache, out):
    from .labels import truth
    from .score import free_decode, gop_features
    rows, _ = load_cache(cache)
    lps = load_lp(lp_path)
    n = 0
    with open(out, "w") as f:
        for r in rows:
            pron, tg = eval_targets(r)
            if not tg:
                continue
            lp = lps[r["id"]]
            feats, _, _ = gop_features(lp, pron, [j for _, j in tg], [0] * len(pron))
            free, _ = free_decode(lp, pron)
            for (t, j), ft in zip(tg, feats):
                fd = free[j]
                v, heard = truth(r, t)
                f.write(json.dumps({"id": r["id"], "speaker": r["speaker"], "corpus": r["corpus"],
                                    "age": r.get("age"), "word": r["word"], "function_word": False,
                                    "simulated": False, "label": "correct" if v == "correct" else
                                    ("deletion" if v == "omission" else "substitution"),
                                    "verdict": v, "heard": heard, "free_label": fd["label"],
                                    "free_heard": fd["heard"], "free_conf": fd["confidence"], **ft},
                                   default=float) + "\n")
                n += 1
    print("targets", n)


# ------------------------------------------------------------------ end to end
_AN = None


class LiteAnalyzer:
    """Analyzer without a recognizer: every call supplies precomputed log-posteriors."""

    def __new__(cls, bundle):
        from .analyzer import Analyzer
        an = Analyzer.__new__(Analyzer)
        bundle = Path(bundle)
        an.meta = json.loads((bundle / "bundle.json").read_text())
        an.model_version = an.meta["model_version"]
        an.scorer = json.loads((bundle / "scorer.json").read_text())
        an.gates = json.loads((bundle / "gates.json").read_text())
        an.models = None
        return an


def _init(bundle):
    global _AN
    _AN = LiteAnalyzer(bundle)


def _run(job):
    payload, request, lp = job
    try:
        res = _AN.analyze(payload, request, lp=lp)
    except Exception as e:  # surface request errors instead of breaking the pool
        raise RuntimeError(f"{type(e).__name__}: {e} for {request}") from None
    return {"quality": res["quality"]["reason"], "matched": res["word_match"]["matched"],
            "match_score": res["word_match"]["score"], "targets": res["targets"]}


def run_jobs(bundle, jobs, workers=8):
    with Pool(workers, initializer=_init, initargs=(str(bundle),)) as pool:
        return pool.map(_run, jobs, chunksize=16)


def wilson(k, n, z=1.96):
    if not n:
        return None
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return [round(c - h, 4), round(c + h, 4)]


def summarize(items):
    """items: dicts with truth (verdict, heard), pred (verdict, heard, pattern)."""
    n = len(items)
    y = np.array([i["truth"] != "correct" for i in items], bool)
    err = np.array([i["pred"] in ERR for i in items], bool)
    ok = np.array([i["pred"] == "correct" for i in items], bool)
    tp = int((err & y).sum())
    named = [i for i in items if i["pred"] in ERR and (i["pred_heard"] is not None or i["pred"] == "omission")]
    id_ok = sum(identity_ok(i) for i in named)
    return {"targets": n, "errors": int(y.sum()), "error_verdicts": int(err.sum()),
            "error_precision": round(tp / err.sum(), 4) if err.sum() else None,
            "error_precision_ci95": wilson(tp, int(err.sum())),
            "error_recall": round(tp / y.sum(), 4) if y.sum() else None,
            "false_error_rate": round(float((err & ~y).sum() / max((~y).sum(), 1)), 4),
            "correct_verdicts": int(ok.sum()),
            "correct_verdict_accuracy": round(float((ok & ~y).sum() / ok.sum()), 4) if ok.sum() else None,
            "coverage": round(float((err | ok).mean()), 4) if n else None,
            "named": len(named), "named_identity_correct": id_ok,
            "named_identity_precision": round(id_ok / len(named), 4) if named else None}


def identity_ok(i):
    if i["pred"] == "omission":
        return i["truth"] == "omission"
    return i["truth"] == "substitution" and i["truth_heard"] is not None and \
        (i["truth_heard"] == i["pred_heard"] or (i["pred_heard"] == "T" and i["truth_heard"] == "DX"))


def report(items):
    out = {"all": summarize(items)}
    for corpus in sorted({i["corpus"] for i in items}):
        out[f"corpus:{corpus}"] = summarize([i for i in items if i["corpus"] == corpus])
    for g in GROUPS:
        sub = [i for i in items if group_of(i["expected"]) == g]
        out[f"group:{g}"] = summarize(sub)
        for corpus in sorted({i["corpus"] for i in items}):
            out[f"group:{g}:{corpus}"] = summarize([i for i in sub if i["corpus"] == corpus])
    pats = Counter((i["pred_pattern"], i["expected"], i["pred_heard"]) for i in items if i["pred"] in ERR)
    out["named_patterns"] = {}
    for (pat, e, h), c in sorted(pats.items(), key=lambda kv: -kv[1]):
        if pat is None and h is None:
            continue
        sub = [i for i in items if i["pred"] in ERR and i["pred_pattern"] == pat and i["expected"] == e
               and i["pred_heard"] == h]
        out["named_patterns"][f"{e}->{h or '∅'} ({pat})"] = {"n": c, "identity_correct": sum(identity_ok(i) for i in sub)}
    return out


def cmd_e2e(bundle, lp_path, cache, out_dir, shuffle=False, workers=8):
    from .labels import truth
    from .lexicon import align
    rows, audio = load_cache(cache)
    lps = load_lp(lp_path)
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    jobs, meta = [], []
    for r in rows:
        x = audio[r["id"]]
        payload = wav_bytes(x)
        pron, tg = eval_targets(r)
        for t, j in tg:
            req = {"word": r["word"], "pronunciation": pron, "targets": [{"index": j, "phone": t["expected"]}]}
            jobs.append((payload, req, lps[r["id"]]))
            v, heard = truth(r, t)
            meta.append({"id": r["id"], "speaker": r["speaker"], "corpus": r["corpus"], "word": r["word"],
                         "index": j, "expected": t["expected"], "truth": v, "truth_heard": heard,
                         "raw_verdict": t["verdict"]})
    results = run_jobs(bundle, jobs, workers)
    items = []
    with (out_dir / "predictions.jsonl").open("w") as f:
        for m, res in zip(meta, results):
            tv = res["targets"][0]
            item = {**m, "pred": tv["verdict"], "pred_heard": tv["heard"], "pred_pattern": tv["pattern"],
                    "confidence": tv["confidence"], "gate": res["quality"], "matched": res["matched"],
                    "match_score": res["match_score"]}
            items.append(item)
            f.write(json.dumps(item) + "\n")
    rep = {"bundle": str(bundle), "cache": cache, "requests": len(jobs),
           "gate_rejected": round(np.mean([i["gate"] is not None for i in items]), 4),
           "word_match_rejected": round(np.mean([i["gate"] is None and not i["matched"] for i in items]), 4),
           **report(items)}
    if shuffle:
        rng = random.Random(23)
        rows = [r for r in rows if eval_targets(r)[1]]
        prompts = [eval_targets(r)[0] for r in rows]
        words = [r["word"] for r in rows]
        wjobs = []
        for k, r in enumerate(rows):
            for _ in range(50):
                j = rng.randrange(len(rows))
                if words[j] != words[k] and align(prompts[k], prompts[j])[1] > 1.0:
                    break
            else:
                continue
            o = rows[j]
            t, ti = rng.choice(eval_targets(o)[1])
            wjobs.append((wav_bytes(audio[r["id"]]), {"word": o["word"], "pronunciation": prompts[j],
                                                      "targets": [{"index": ti, "phone": t["expected"]}]},
                          lps[r["id"]]))
        wres = run_jobs(bundle, wjobs, workers)
        v = [w["targets"][0]["verdict"] for w in wres]
        rep["wrong_prompt"] = {"n": len(v), "error_verdict_rate": round(float(np.mean([x in ERR for x in v])), 4),
                               "error_verdicts": int(sum(x in ERR for x in v)),
                               "any_verdict_rate": round(float(np.mean([x != "unsure" for x in v])), 4)}
    (out_dir / "e2e.json").write_text(json.dumps(rep, indent=2) + "\n")
    brief = {k: {kk: rep[k][kk] for kk in ("targets", "errors", "error_verdicts", "error_precision", "error_recall",
                                           "false_error_rate", "correct_verdict_accuracy", "coverage")}
             for k in rep if k.startswith("group:") and k.count(":") == 1 or k == "all"}
    print(json.dumps({"gate_rejected": rep["gate_rejected"], "word_match_rejected": rep["word_match_rejected"],
                      **brief, "wrong_prompt": rep.get("wrong_prompt")}, indent=1))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("lp"); a.add_argument("model"); a.add_argument("cache"); a.add_argument("out")
    b = sub.add_parser("per"); b.add_argument("lp"); b.add_argument("cache"); b.add_argument("out")
    c = sub.add_parser("feats"); c.add_argument("lp"); c.add_argument("cache"); c.add_argument("out")
    d = sub.add_parser("e2e"); d.add_argument("bundle"); d.add_argument("lp"); d.add_argument("cache")
    d.add_argument("out"); d.add_argument("--shuffle", action="store_true"); d.add_argument("--workers", type=int, default=8)
    args = ap.parse_args()
    if args.cmd == "lp":
        cmd_lp(args.model, args.cache, args.out)
    elif args.cmd == "per":
        cmd_per(args.lp, args.cache, args.out)
    elif args.cmd == "feats":
        cmd_feats(args.lp, args.cache, args.out)
    else:
        cmd_e2e(args.bundle, args.lp, args.cache, args.out, args.shuffle, args.workers)


if __name__ == "__main__":
    main()
