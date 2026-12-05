"""Phase-4 recognizer training manifests (weak sounds upweighted) and the Colab upload stage.

    python -m cadence_model.p4train_data so-train     # SpeechOcean SO-A children + adult train half
    python -m cadence_model.p4train_data manifests    # extra manifests for train.py --extra
    python -m cadence_model.p4train_data stage        # int16 npz + code tar, split in 40 MB parts

SpeechOcean sentences enter training with their canonical phones only when no consonant in the
clip is a majority-rated error; SO-B children and the adult eval half stay out (held-out views).
UltraSuite and phase-2 TEST are never staged.

Weak-sound weighting: a row gets ``WEAK_COPIES`` extra copies if its phones contain a rare weak
target (TH, CH, SH, ZH, JH), a word-final L (dark L), or a T between vowels (flap context); DH and
non-final L are frequent already and get no extra copies.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import tarfile

import numpy as np

from .phones import VOWELS, normalize_arpabet

REPO = Path(__file__).resolve().parents[2]
W = REPO / "work/cadence-rebuild-20261204"
P4C = W / "phase4/cache"
STAGE = W / "phase4/upload"
WEAK_COPIES = 2
RARE = {"TH", "CH", "SH", "ZH", "JH"}
VOC = set(VOWELS) | {"ER"}


def weak(phones):
    if RARE & set(phones):
        return True
    if phones and phones[-1] == "L":
        return True
    return any(p == "T" and 0 < k < len(phones) - 1 and phones[k - 1] in VOC | {"R"} and phones[k + 1] in VOC
               for k, p in enumerate(phones))


def so_train():
    from . import speechocean as so
    from .p4data import halves
    from .talkbank import read_wav16
    data = so.COHORT.read_bytes()
    if hashlib.sha256(data).hexdigest() != so.COHORT_SHA:
        raise SystemExit("SpeechOcean position cohort changed")
    c = json.loads(data)
    assert c["authorPartition"] == "train" and c["authorTestObjectsDecoded"] is False
    kids = {x["speakerId"]: x["age"] for x in c["clips"] if 6 <= x["age"] <= 12}
    kid_side = so.so_split(kids)
    adults = {x["speakerId"]: x["age"] for x in c["clips"] if x["age"] >= 18}
    adult_side = halves({f"so-{s}": a for s, a in adults.items()})
    bad = {r["clipId"] for r in c["rows"] if so.truth_of(r["raterCounts"]) == "error"}
    rows, audio = [], {}
    for x in c["clips"]:
        s, age = x["speakerId"], x["age"]
        use = (6 <= age <= 12 and kid_side[s] == "A") or (age >= 18 and adult_side[f"so-{s}"] == "train")
        if not use or x["id"] in bad:
            continue
        rid = f"so-train:{x['id']}"
        audio[rid] = read_wav16(x["audioPath"]).astype(np.float32)
        rows.append({"id": rid, "speaker": f"so-{s}", "age": age,
                     "phones": [normalize_arpabet(p) for p in x["canonicalPhones"]],
                     "cache": "work/cadence-rebuild-20261204/phase4/cache/so-train-audio.npz"})
    P4C.mkdir(parents=True, exist_ok=True)
    np.savez(P4C / "so-train-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
    with (P4C / "so-train.jsonl").open("w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    print(json.dumps({"clips": len(rows), "children": len({r["speaker"] for r in rows if r["age"] <= 12}),
                      "adults": len({r["speaker"] for r in rows if r["age"] >= 18}),
                      "excluded_majority_error_clips": len(bad),
                      "hours": round(sum(len(v) for v in audio.values()) / 16000 / 3600, 3)}))


def read(p):
    return [json.loads(l) for l in Path(p).read_text().splitlines() if l]


def copies(rows, n=WEAK_COPIES):
    out = []
    for r in rows:
        if weak(r["phones"]):
            out += [{**r, "id": f"{r['id']}#w{k}"} for k in range(n)]
    return out


def manifests():
    jibo = [{"id": r["id"], "speaker": r["speaker"], "phones": r["phones"],
             "cache": "work/cadence-rebuild-20261204/model/cache/train_outer-audio.npz"}
            for r in read(W / "model/cache/train_outer.jsonl")]
    gfta = read(W / "phase2/cache/gfta-actual-extra.jsonl")
    sot = read(P4C / "so-train.jsonl")
    sets = {
        # base data (JIBO is loaded by train.py itself) + weak copies of every source
        "p4-base": gfta + sot + copies(jibo) + copies(gfta) + copies(sot),
        # ablation: + canonical OCSC rows that contain weak targets (typical 4-9 y connected speech)
        "p4-ocsc": gfta + sot + copies(jibo) + copies(gfta) + copies(sot) + ocsc_weak(),
        # ablation: same data, no weak upweighting
        "p4-noweak": gfta + sot,
    }
    stats = {}
    for name, rows in sets.items():
        with (P4C / f"{name}.jsonl").open("w") as f:
            for r in rows:
                f.write(json.dumps({k: r[k] for k in ("id", "speaker", "phones", "cache")}) + "\n")
        stats[name] = {"rows": len(rows), "weak_copies": sum("#w" in r["id"] for r in rows)}
    stats["weak_fraction"] = {"jibo": round(np.mean([weak(r["phones"]) for r in jibo]), 3),
                              "gfta": round(np.mean([weak(r["phones"]) for r in gfta]), 3),
                              "so-train": round(np.mean([weak(r["phones"]) for r in sot]), 3)}
    (P4C / "train-manifests.json").write_text(json.dumps(stats, indent=1) + "\n")
    print(json.dumps(stats))


def ocsc_weak():
    """Weak-target OCSC rows (canonical labels) as their own small cache, for the OCSC ablation."""
    rows = [r for r in read(W / "phase2/cache/ocsc-sub-extra.jsonl") if weak(r["phones"])]
    with np.load(W / "phase2/cache/ocsc-sub-audio.npz") as d:
        audio = {r["id"]: d[r["id"].replace(":", "__")] for r in rows}
    np.savez(P4C / "ocsc-weak-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
    rel = "work/cadence-rebuild-20261204/phase4/cache/ocsc-weak-audio.npz"
    return [{**r, "cache": rel} for r in rows]


def stage2():
    """Training inputs only (evaluation inference runs on the Mac): JIBO outer/inner, GFTA, SO-train,
    OCSC weak rows, manifests, code and the A-ep8 checkpoint. 40 MB parts + SHA256SUMS."""
    import shutil
    out = W / "phase4/upload2"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    npz = {"train_outer": W / "model/cache/train_outer-audio.npz", "inner": W / "model/cache/inner-audio.npz",
           "gfta": W / "phase2/cache/gfta-audio.npz", "so-train": P4C / "so-train-audio.npz",
           "ocsc-weak": P4C / "ocsc-weak-audio.npz"}
    blobs = {}
    for name, path in npz.items():
        with np.load(path) as d:
            buf = io.BytesIO()
            np.savez(buf, **{k: np.clip(np.round(d[k] * 32767), -32768, 32767).astype(np.int16) for k in d.files})
        blobs[f"{name}.i16.npz"] = (buf.getvalue(), str(path.relative_to(REPO)))
    tbuf = io.BytesIO()
    with tarfile.open(fileobj=tbuf, mode="w") as t:
        for p in sorted((REPO / "research/cadence_model").glob("*.py")):
            t.add(p, arcname=str(p.relative_to(REPO)))
        for p in [W / "model/cache/train_outer.jsonl", W / "model/cache/inner.jsonl",
                  W / "phase2/cache/gfta.jsonl", W / "phase2/percept-r-reserved-overlap.json",
                  *sorted(P4C.glob("p4-*.jsonl")), P4C / "so-train.jsonl",
                  *sorted((W / "model/runs/A-base/ckpt-ep8.00").iterdir())]:
            t.add(p, arcname=str(p.relative_to(REPO)))
    blobs["code-data.tar"] = (tbuf.getvalue(), None)
    sums, dest = [], {}
    for name, (data, src) in blobs.items():
        sums.append(f"{hashlib.sha256(data).hexdigest()}  {name}")
        dest[name] = src
        for k in range(0, len(data), 40 * 2 ** 20):
            (out / f"{name}.part.{k // (40 * 2 ** 20):03d}").write_bytes(data[k:k + 40 * 2 ** 20])
    (out / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    (out / "DEST.json").write_text(json.dumps(dest, indent=1) + "\n")
    print("staged", sum(len(d) for d, _ in blobs.values()) / 2 ** 20, "MB in", len(list(out.glob("*.part.*"))), "parts")


def stage():
    """int16 npz (float32 / 32767 restored on the VM) + code/manifest tar, 40 MB parts, SHA256SUMS."""
    STAGE.mkdir(parents=True, exist_ok=True)
    npz = {"train_outer": W / "model/cache/train_outer-audio.npz", "inner": W / "model/cache/inner-audio.npz",
           "gfta": W / "phase2/cache/gfta-audio.npz", "ocsc-sub": W / "phase2/cache/ocsc-sub-audio.npz",
           "cal": W / "phase2/cache/cal-audio.npz", "so": W / "phase3/cache/so-audio.npz",
           "so-train": P4C / "so-train-audio.npz", "so-adult": P4C / "so-adult-audio.npz",
           "tts": P4C / "tts-audio.npz", "arctic": P4C / "arctic-audio.npz"}
    blobs = {}
    for name, path in npz.items():
        with np.load(path) as d:
            buf = io.BytesIO()
            np.savez(buf, **{k: np.clip(np.round(d[k] * 32767), -32768, 32767).astype(np.int16) for k in d.files})
        blobs[f"{name}.i16.npz"] = (buf.getvalue(), str(path.relative_to(REPO)))
    tbuf = io.BytesIO()
    with tarfile.open(fileobj=tbuf, mode="w") as t:
        for p in sorted((REPO / "research/cadence_model").glob("*.py")):
            t.add(p, arcname=str(p.relative_to(REPO)))
        for p in [W / "model/cache/train_outer.jsonl", W / "model/cache/inner.jsonl", W / "phase2/cache/cal.jsonl",
                  W / "phase2/cache/gfta.jsonl", W / "phase2/cache/gfta-actual-extra.jsonl",
                  W / "phase2/cache/ocsc-sub-extra.jsonl", W / "phase2/split.json",
                  W / "phase3/cache/so.jsonl", *sorted(P4C.glob("*.jsonl"))]:
            t.add(p, arcname=str(p.relative_to(REPO)))
        for p in sorted((W / "model/runs/A-base/ckpt-ep8.00").iterdir()):
            t.add(p, arcname=str(p.relative_to(REPO)))
    blobs["code-data.tar"] = (tbuf.getvalue(), None)
    sums, dest = [], {}
    for name, (data, src) in blobs.items():
        sums.append(f"{hashlib.sha256(data).hexdigest()}  {name}")
        dest[name] = src
        for k in range(0, len(data), 40 * 2 ** 20):
            (STAGE / f"{name}.part.{k // (40 * 2 ** 20):03d}").write_bytes(data[k:k + 40 * 2 ** 20])
    (STAGE / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    (STAGE / "DEST.json").write_text(json.dumps(dest, indent=1) + "\n")
    print("staged", sum(len(d) for d, _ in blobs.values()) / 2 ** 20, "MB in", len(list(STAGE.glob("*.part.*"))), "parts")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["so-train", "manifests", "stage", "stage2"])
    a = ap.parse_args()
    {"so-train": so_train, "manifests": manifests, "stage": stage, "stage2": stage2}[a.cmd]()


if __name__ == "__main__":
    main()
