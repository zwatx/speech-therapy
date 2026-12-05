"""Phase-4 per-recognizer evaluation inputs.

    python -m cadence_model.p4feats lp DIR MODEL [--sets a,b,...]   # log-posteriors (GPU/MPS)
    python -m cadence_model.p4feats feats DIR [--flap] [--workers 8]  # scorer-fit feats + traces (CPU)

``lp`` writes DIR/<set>-lp.npz for gfta (phase-2 GFTA, sealed-overlap rows excluded), inner (JIBO
TRAIN-inner), cal, so-child, so-adult, tts, arctic and uxtd (UltraSuite: local only). Sets whose
audio cache is missing are skipped. ``feats`` writes DIR/<variant>/{gfta,inner,cal}-feats.jsonl in
the phase-2 formats (for ``p4scorer``) and DIR/<variant>/<set>-trace.jsonl (for ``p4compare``),
where variant is ``flap`` or ``base``.
"""
import argparse
import json
from multiprocessing import Pool
from pathlib import Path

import numpy as np

SETS = ["gfta", "inner", "cal", "so-child", "so-adult", "tts", "arctic", "uxtd"]
TRACE_SETS = ["cal", "so-child", "so-adult", "tts", "arctic", "uxtd", "test"]  # test: only when test-lp.npz is placed (final check)


def _source(name):
    from .p2eval import quantize
    if name == "gfta":
        from .talkbank import load_cache
        rows, audio = load_cache("gfta")
        return [r["id"] for r in rows], audio
    if name == "inner":
        from .jibo import load_audio, load_manifest
        from .mdd import CACHE
        rows = load_manifest(CACHE / "inner.jsonl")
        return [r["id"] for r in rows], load_audio(CACHE / "inner-audio.npz")
    from .p4trace import load_source
    rows, audio = load_source(name)
    return [r["id"] for r in rows], audio


def cmd_lp(d, model, sets):
    from .infer import load_models, logprobs
    from .p2eval import quantize
    d.mkdir(parents=True, exist_ok=True)
    models = None
    for s in sets:
        out = d / f"{s}-lp.npz"
        if out.exists():
            continue
        try:
            ids, audio = _source(s)
        except FileNotFoundError as e:
            print("skip", s, e)
            continue
        models = models or load_models(model)
        lps = logprobs(models, [quantize(audio[i]) for i in ids])
        np.savez_compressed(out, **{i.replace(":", "__"): lp.astype(np.float16) for i, lp in zip(ids, lps)})
        print("saved", out, len(ids), flush=True)


FLAP = False
VOICING = False


def _init(flap, bundle, voicing=False):
    global FLAP, VOICING
    FLAP, VOICING = flap, voicing
    from . import p4trace
    p4trace._init(bundle)
    p4trace.FLAP, p4trace.VOICING = flap, voicing


def _gfta_row(job):
    from .labels import truth
    from .p2eval import eval_targets
    from .score import free_decode, gop_features
    r, lp = job
    pron, tg = eval_targets(r)
    if not tg:
        return []
    feats, _, _ = gop_features(lp, pron, [j for _, j in tg], [0] * len(pron), flap=FLAP, voicing=VOICING)
    free, _ = free_decode(lp, pron, flap=FLAP, voicing=VOICING)
    out = []
    for (t, j), ft in zip(tg, feats):
        fd = free[j]
        v, heard = truth(r, t)
        out.append({"id": r["id"], "speaker": r["speaker"], "corpus": r["corpus"], "age": r.get("age"),
                    "word": r["word"], "function_word": False, "simulated": False,
                    "label": "correct" if v == "correct" else ("deletion" if v == "omission" else "substitution"),
                    "verdict": v, "heard": heard, "free_label": fd["label"], "free_heard": fd["heard"],
                    "free_conf": fd["confidence"], **ft})
    return out


def _inner_row(job):
    from .mdd import eligible
    from .score import free_decode, gop_features
    row, lp = job
    if not eligible(row):
        return []
    canon, targets = row["canonical"], row["targets"]
    feats, _, _ = gop_features(lp, canon, [t["index"] for t in targets], row["owners"], flap=FLAP, voicing=VOICING)
    free, _ = free_decode(lp, canon, flap=FLAP, voicing=VOICING)
    out = []
    for t, f in zip(targets, feats):
        fd = free[t["index"]]
        out.append({"id": row["id"], "speaker": row["speaker"], "task": row["task"],
                    "function_word": t["function_word"], "label": t["label"], "heard": t["heard"],
                    "simulated": False, "free_label": fd["label"], "free_heard": fd["heard"],
                    "free_conf": fd["confidence"], **f})
    return out


def _write(pool, fn, jobs, path):
    n = 0
    with open(path, "w") as f:
        for res in pool.imap(fn, jobs, chunksize=16):
            for item in res:
                f.write(json.dumps(item, default=float) + "\n")
                n += 1
    print("wrote", path, n, flush=True)


def cmd_feats(d, flap, workers, bundle, voicing=False):
    from .p2eval import load_lp
    from .p4trace import load_source, trace_row
    out = d / (("flap" if flap else "base") + ("-voicing" if voicing else ""))
    out.mkdir(parents=True, exist_ok=True)
    with Pool(workers, initializer=_init, initargs=(flap, str(bundle), voicing)) as pool:
        if (d / "gfta-lp.npz").exists() and not (out / "gfta-feats.jsonl").exists():
            from .talkbank import load_cache
            rows, _ = load_cache("gfta")
            lps = load_lp(d / "gfta-lp.npz")
            _write(pool, _gfta_row, [(r, lps[r["id"]]) for r in rows], out / "gfta-feats.jsonl")
        if (d / "cal-lp.npz").exists() and not (out / "cal-feats.jsonl").exists():
            from .talkbank import load_cache
            rows, _ = load_cache("cal")
            lps = load_lp(d / "cal-lp.npz")
            # ``lp`` stores only CAL rows with evaluation targets (p4trace.load_source); rows without
            # targets give no features, so skipping them changes nothing.
            _write(pool, _gfta_row, [(r, lps[r["id"]]) for r in rows if r["id"] in lps], out / "cal-feats.jsonl")
        if (d / "inner-lp.npz").exists() and not (out / "inner-feats.jsonl").exists():
            from .jibo import load_manifest
            from .mdd import CACHE
            rows = load_manifest(CACHE / "inner.jsonl")
            lps = load_lp(d / "inner-lp.npz")
            _write(pool, _inner_row, [(r, lps[r["id"]]) for r in rows], out / "inner-feats.jsonl")
        for s in TRACE_SETS:
            if not (d / f"{s}-lp.npz").exists() or (out / f"{s}-trace.jsonl").exists():
                continue
            rows, audio = load_source(s)
            lps = load_lp(d / f"{s}-lp.npz")
            _write(pool, trace_row, [(r, audio[r["id"]], lps[r["id"]]) for r in rows], out / f"{s}-trace.jsonl")


def main():
    from .p4trace import DEFAULT_BUNDLE
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("lp"); a.add_argument("dir", type=Path); a.add_argument("model")
    a.add_argument("--sets", default=",".join(SETS))
    b = sub.add_parser("feats"); b.add_argument("dir", type=Path); b.add_argument("--flap", action="store_true"); b.add_argument("--voicing", action="store_true")
    b.add_argument("--workers", type=int, default=8); b.add_argument("--bundle", default=str(DEFAULT_BUNDLE))
    x = ap.parse_args()
    if x.cmd == "lp":
        cmd_lp(x.dir, x.model, x.sets.split(","))
    else:
        cmd_feats(x.dir, x.flap, x.workers, x.bundle, x.voicing)


if __name__ == "__main__":
    main()
