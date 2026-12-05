"""Phase-3 SpeechOcean762 TRAIN (ages 6–12) single-word requests for the Cadence service.

    python -m cadence_model.speechocean cache BUNDLE            # align sentences, cut words, save audio
    python -m cadence_model.speechocean lp BUNDLE OUT.npz        # word-level log-posteriors
    python -m cadence_model.speechocean feats LP.npz OUT.jsonl   # scorer features + vote truth
    python -m cadence_model.speechocean e2e BUNDLE LP.npz OUT_DIR

Only the author TRAIN partition is used, through the frozen position cohort (sha256-pinned); the
SpeechOcean author TEST partition is closed in this repository and never opened here.

Sentences are cut into words (phase3/STATUS.md P1): the canonical sentence is CTC-Viterbi aligned
with the bundle's recognizer, each word spans from the midpoint between neighbouring words' aligned
spikes (0.30 s outside the outer spikes for the first/last word) and is then analysed on its own,
exactly like an app request. Truth comes from the five expert accuracy votes (0/1/2):
``correct`` = all raters 2, ``error`` = at least 3 raters < 2, otherwise ``ambiguous``.
"""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path

import numpy as np

from .phones import CONSONANTS, normalize_arpabet
from .talkbank import read_wav16

REPO = Path(__file__).resolve().parents[2]
COHORT = REPO / "research/audio-head/outputs/multiphone-20260927/position-data-v1/cohort.json"
COHORT_SHA = "3b70d6822cf02e3d4be50274b99853784a454d8fb80f939ade3940cb7b2a6864"
P3 = REPO / "work/cadence-rebuild-20261204/phase3"
CACHE = P3 / "cache"
SALT = "cadence-phase3:"
EDGE_S = 0.30
FRAME_S = 0.02


def truth_of(counts):
    """counts = [n0, n1, n2] rater votes -> 'correct' | 'error' | 'ambiguous'."""
    n0, n1, n2 = counts
    if n0 + n1 == 0:
        return "correct"
    if n0 + n1 >= 3:
        return "error"
    return "ambiguous"


def so_split(speakers_with_age):
    """P2: within age bands 6–8 / 9–12, children sorted by sha256(SALT+id) alternate SO-A, SO-B."""
    bands = defaultdict(list)
    for spk, age in speakers_with_age.items():
        bands["6-8" if age <= 8 else "9-12"].append(spk)
    side = {}
    for band, spks in sorted(bands.items()):
        order = sorted(spks, key=lambda s: hashlib.sha256((SALT + s).encode()).hexdigest())
        for k, s in enumerate(order):
            side[s] = "A" if k % 2 == 0 else "B"
    return side


def load_cohort():
    data = COHORT.read_bytes()
    if hashlib.sha256(data).hexdigest() != COHORT_SHA:
        raise SystemExit("SpeechOcean position cohort changed")
    c = json.loads(data)
    if c["authorPartition"] != "train" or c["authorTestObjectsDecoded"] is not False:
        raise SystemExit("cohort is not the TRAIN-only frozen cohort")
    clips = {x["id"]: x for x in c["clips"] if 6 <= x["age"] <= 12}
    rows = [r for r in c["rows"] if r["clipId"] in clips]
    return clips, rows


def word_spans(lp, words):
    """(start_s, end_s) per word from a Viterbi alignment of the whole canonical sentence."""
    from .score import forced_align
    canon, owner = [], []
    for k, w in enumerate(words):
        for p in w:
            canon.append(p)
            owner.append(k)
    spans, _ = forced_align(lp, canon)
    first = {}
    last = {}
    for (a, b), k in zip(spans, owner):
        first.setdefault(k, a)
        last[k] = b
    T = lp.shape[0]
    out = []
    for k in range(len(words)):
        if k == 0:
            start = max(0.0, first[k] * FRAME_S - EDGE_S)
        else:
            start = ((last[k - 1] + first[k]) / 2 + 0.5) * FRAME_S
        if k == len(words) - 1:
            end = min(T * FRAME_S, (last[k] + 1) * FRAME_S + EDGE_S)
        else:
            end = ((last[k] + first[k + 1]) / 2 + 0.5) * FRAME_S
        out.append((round(start, 3), round(end, 3)))
    return out


def cmd_cache(bundle):
    from .infer import load_models, logprobs
    from .p2eval import quantize
    clips, rows = load_cohort()
    meta = json.loads((Path(bundle) / "bundle.json").read_text())
    models = load_models(",".join(str((Path(bundle) / p).resolve()) for p in meta["models"]))
    by_word = defaultdict(list)
    for r in rows:
        by_word[(r["clipId"], r["wordIndex"])].append(r)
    side = so_split({c["speakerId"]: c["age"] for c in clips.values()})
    CACHE.mkdir(parents=True, exist_ok=True)
    ids = sorted(clips)
    out_rows, audio = [], {}
    for b in range(0, len(ids), 32):
        batch = ids[b:b + 32]
        xs = [quantize(read_wav16(clips[i]["audioPath"])) for i in batch]
        lps = logprobs(models, xs)
        for cid, x, lp in zip(batch, xs, lps):
            c = clips[cid]
            words = [[normalize_arpabet(p) for p in w["phones"]] for w in c["words"]]
            spans = word_spans(lp, words)
            for wi, (w, (s, e)) in enumerate(zip(words, spans)):
                tg = by_word.get((cid, wi))
                if not tg or len(w) < 2:
                    continue
                targets = []
                for r in sorted(tg, key=lambda r: r["phoneIndex"]):
                    exp = normalize_arpabet(r["canonicalRaw"])
                    if exp not in CONSONANTS or w[r["phoneIndex"]] != exp:
                        continue
                    targets.append({"index": r["phoneIndex"], "expected": exp, "rater_counts": r["raterCounts"],
                                    "rater_scores": r["raterScores"], "mean_rating": r["meanRating"],
                                    "truth": truth_of(r["raterCounts"]), "row_id": r["id"]})
                if not targets:
                    continue
                rid = f"so:{cid}:{wi}"
                audio[rid] = x[int(s * 16000):int(e * 16000)].astype(np.float32)
                out_rows.append({"id": rid, "corpus": "speechocean", "speaker": f"so-{c['speakerId']}",
                                 "so_split": side[c["speakerId"]], "age": c["age"], "clip": cid,
                                 "word_index": wi, "word": c["words"][wi]["text"].lower(), "pronunciation": w,
                                 "seg_start": s, "seg_end": e, "targets": targets})
        print(f"  {min(b + 32, len(ids))}/{len(ids)} clips", flush=True)
    with (CACHE / "so.jsonl").open("w") as f:
        for r in out_rows:
            f.write(json.dumps(r) + "\n")
    np.savez(CACHE / "so-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
    tg = [t for r in out_rows for t in r["targets"]]
    stats = {"words": len(out_rows), "targets": len(tg), "speakers": len({r["speaker"] for r in out_rows}),
             "truth": {k: sum(t["truth"] == k for t in tg) for k in ("correct", "error", "ambiguous")},
             "so_split_children": {s: len({r["speaker"] for r in out_rows if r["so_split"] == s}) for s in "AB"},
             "seconds": round(sum(len(v) for v in audio.values()) / 16000, 1)}
    (CACHE / "so-stats.json").write_text(json.dumps(stats, indent=2) + "\n")
    print(json.dumps(stats))


def load_so():
    rows = [json.loads(l) for l in (CACHE / "so.jsonl").read_text().splitlines()]
    with np.load(CACHE / "so-audio.npz") as d:
        audio = {k.replace("__", ":"): d[k] for k in d.files}
    return rows, audio


def cmd_lp(bundle, out):
    from .infer import load_models, logprobs
    from .p2eval import quantize
    rows, audio = load_so()
    meta = json.loads((Path(bundle) / "bundle.json").read_text())
    models = load_models(",".join(str((Path(bundle) / p).resolve()) for p in meta["models"]))
    ids = [r["id"] for r in rows]
    lps = logprobs(models, [quantize(audio[i]) for i in ids])
    np.savez_compressed(out, **{i.replace(":", "__"): lp.astype(np.float16) for i, lp in zip(ids, lps)})
    print("saved", out, len(ids))


def cmd_feats(lp_path, out):
    from .p2eval import load_lp
    from .score import free_decode, gop_features
    rows, _ = load_so()
    lps = load_lp(lp_path)
    n = 0
    with open(out, "w") as f:
        for r in rows:
            lp, pron = lps[r["id"]], r["pronunciation"]
            feats, _, _ = gop_features(lp, pron, [t["index"] for t in r["targets"]], [0] * len(pron))
            free, _ = free_decode(lp, pron)
            for t, ft in zip(r["targets"], feats):
                fd = free[t["index"]]
                f.write(json.dumps({"id": r["id"], "speaker": r["speaker"], "corpus": "speechocean",
                                    "so_split": r["so_split"], "age": r["age"], "word": r["word"],
                                    "function_word": False, "simulated": False,
                                    "label": {"correct": "correct", "error": "substitution"}.get(t["truth"], "ambiguous"),
                                    "truth": t["truth"], "rater_counts": t["rater_counts"],
                                    "free_label": fd["label"], "free_heard": fd["heard"],
                                    "free_conf": fd["confidence"], **ft}, default=float) + "\n")
                n += 1
    print("targets", n)


def cmd_e2e(bundle, lp_path, out_dir, workers=8):
    from .p2eval import load_lp, run_jobs, wav_bytes
    rows, audio = load_so()
    lps = load_lp(lp_path)
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    jobs, meta = [], []
    for r in rows:
        payload = wav_bytes(audio[r["id"]])
        for t in r["targets"]:
            req = {"word": r["word"], "pronunciation": r["pronunciation"],
                   "targets": [{"index": t["index"], "phone": t["expected"]}], "age": r["age"]}
            jobs.append((payload, req, lps[r["id"]]))
            meta.append({"id": r["id"], "speaker": r["speaker"], "so_split": r["so_split"], "age": r["age"],
                         "word": r["word"], "index": t["index"], "expected": t["expected"], "truth": t["truth"],
                         "rater_counts": t["rater_counts"]})
    results = run_jobs(bundle, jobs, workers)
    with (out_dir / "predictions.jsonl").open("w") as f:
        for m, res in zip(meta, results):
            tv = res["targets"][0]
            f.write(json.dumps({**m, "pred": tv["verdict"], "pred_heard": tv["heard"], "pred_pattern": tv["pattern"],
                                "confidence": tv["confidence"], "gate": res["quality"], "matched": res["matched"],
                                "match_score": res["match_score"]}) + "\n")
    print("predictions", len(meta), out_dir / "predictions.jsonl")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("cache"); a.add_argument("bundle")
    b = sub.add_parser("lp"); b.add_argument("bundle"); b.add_argument("out")
    c = sub.add_parser("feats"); c.add_argument("lp"); c.add_argument("out")
    d = sub.add_parser("e2e"); d.add_argument("bundle"); d.add_argument("lp"); d.add_argument("out")
    d.add_argument("--workers", type=int, default=8)
    args = ap.parse_args()
    if args.cmd == "cache":
        cmd_cache(args.bundle)
    elif args.cmd == "lp":
        cmd_lp(args.bundle, args.out)
    elif args.cmd == "feats":
        cmd_feats(args.lp, args.out)
    else:
        cmd_e2e(args.bundle, args.lp, args.out, args.workers)


if __name__ == "__main__":
    main()
