"""Phase-2 TalkBank data: CAL/TEST split of the clean corpora, segment caches, training manifests.

    python -m cadence_model.talkbank split
    python -m cadence_model.talkbank cache {cal|test|gfta}
    python -m cadence_model.talkbank train-manifests [--ocsc-hours 4]

* Clean corpora (never in Pasketti's training data): Preston and Torrington Eaton (PNT; the NWR
  nonword task shares the same children and follows their split but is not evaluated).
  Children are split deterministically by sha256("cadence-phase2:" + speaker): within each
  corpus, speakers sorted by hash alternate CAL, TEST, CAL, ... The split is written to
  ``phase2/split.json``. TEST audio is only cached by ``cache test`` (run once, at the end).
* Segments: the CHAT bullet span padded by min(0.15 s, half the gap to the neighbouring child
  utterance in the same recording), resampled to 16 kHz mono.
* Training labels for PERCEPT-GFTA: the transcribed ACTUAL production (%pho), projected to broad
  ARPAbet (diacritics stripped, rhotic diphthongs -> vowel + R, glottal stop dropped).
"""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
import math
from pathlib import Path
import random
import re
import unicodedata

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

from .phones import ipa_to_phones

REPO = Path(__file__).resolve().parents[2]
WS = REPO / "work/cadence-rebuild-20261204"
MANIFESTS = WS / "data/manifests"
P2 = WS / "phase2"
CACHE = P2 / "cache"
CLEAN = ("preston", "torrington-eaton-pnt", "torrington-eaton-nwr")
SALT = "cadence-phase2:"
MAX_PAD = 0.15

_KEEP = {"͡"}  # tie bar
_RHOTIC_DIPH = re.compile("(\\S)͡([ɚɝ])")


def actual_phones(ipa):
    """Broad ARPAbet for a transcribed actual production, or None if a symbol is unmapped."""
    if not ipa:
        return None
    s = unicodedata.normalize("NFD", ipa)
    s = "".join(ch for ch in s if ch in _KEEP or not (unicodedata.combining(ch) or ch in "ˈˌːˑʰʲʷˠˡ˞"))
    s = _RHOTIC_DIPH.sub(lambda m: m.group(1) + " ɹ", s)
    s = s.replace("ɬ", "s").replace("ɮ", "z")  # lateral fricatives = distorted sibilants
    phones, unknown = ipa_to_phones(s)
    if unknown or not phones:
        return None
    return phones


def gfta_excluded():
    """PERCEPT-GFTA speakers never used: numeric IDs of the 80 reserved PERCEPT-R children
    (phase2/percept-r-reserved-overlap.json, childId structural metadata only), the
    PreKHistorySSD group (PrestonHullEdwards2013: longitudinal follow-up of the Preston cohort,
    which is in CAL/TEST) and adults (age >= 18). See LABEL-AUDIT.md section 4."""
    reserved = set(json.loads((P2 / "percept-r-reserved-overlap.json").read_text())["reserved_numeric_ids"])
    return lambda r: (r["speaker"].rsplit("_", 1)[-1] in reserved or r.get("group") == "PreKHistorySSD"
                      or (r.get("age") or 0) >= 18)


def read_rows(corpora=None):
    rows = []
    for line in (MANIFESTS / "talkbank_aligned.jsonl").read_text().splitlines():
        r = json.loads(line)
        if corpora is None or r["corpus"] in corpora:
            rows.append(r)
    return rows


def speaker_key(corpus, speaker):
    # TE-PNT and TE-NWR share children: key the split on the child, not the task.
    # (v1 ids: torrington-eaton-pnt-01LG; v2 ids: torrington-eaton-01LG)
    child = speaker.rsplit("-", 1)[-1] if corpus.startswith("torrington-eaton") else speaker
    group = "torrington-eaton" if corpus.startswith("torrington-eaton") else corpus
    return group, child


def make_split():
    rows = read_rows(CLEAN)
    children = defaultdict(set)
    for r in rows:
        g, c = speaker_key(r["corpus"], r["speaker"])
        children[g].add(c)
    split = {"method": "within corpus, children sorted by sha256('cadence-phase2:'+child); "
                       "alternate CAL, TEST starting with CAL", "salt": SALT, "corpora": {}}
    for g, cs in sorted(children.items()):
        order = sorted(cs, key=lambda c: hashlib.sha256((SALT + c).encode()).hexdigest())
        split["corpora"][g] = {"cal": sorted(order[0::2]), "test": sorted(order[1::2])}
    P2.mkdir(parents=True, exist_ok=True)
    (P2 / "split.json").write_text(json.dumps(split, indent=2) + "\n")
    for g, s in split["corpora"].items():
        print(g, "cal", len(s["cal"]), "test", len(s["test"]))
    return split


def make_split_v2():
    """Manifest v2 (split_group): carry over each child's v1 side, but keep every split_group
    together (Torrington Eaton twin pairs go to the side of their alphabetically first child).
    Preston's split_group 'preston-cohort' binds Preston to GFTA PreKHistorySSD, which is excluded
    from all training and fitting, so within Preston the unit stays the individual child."""
    v1 = json.loads((P2 / "split-v1.json").read_text())["corpora"]
    side = {c: "cal" for g in v1.values() for c in g["cal"]}
    side.update({c: "test" for g in v1.values() for c in g["test"]})
    units = defaultdict(set)
    for r in read_rows(CLEAN):
        g, child = speaker_key(r["corpus"], r["speaker"])
        unit = r["speaker"] if r["split_group"] == "preston-cohort" else r["split_group"]
        units[(g, unit)].add(child)
    split = {"method": "v2: v1 children sides (sha256 alternate) carried over; split_group units kept together "
                       "(twins follow the first twin); Preston unit = child", "salt": SALT, "corpora": {},
             "moved": []}
    for (g, unit), children in sorted(units.items()):
        first = sorted(children)[0]
        s_ = side[first]
        for c in children:
            if side[c] != s_:
                split["moved"].append({"child": c, "from": side[c], "to": s_, "unit": unit})
            split["corpora"].setdefault(g, {"cal": [], "test": []})[s_].append(c)
    for g in split["corpora"].values():
        g["cal"].sort(); g["test"].sort()
    (P2 / "split.json").write_text(json.dumps(split, indent=2) + "\n")
    for g, s_ in split["corpora"].items():
        print(g, "cal", len(s_["cal"]), "test", len(s_["test"]))
    print("moved", split["moved"])


def load_split():
    return json.loads((P2 / "split.json").read_text())


def partition_of(r, split):
    g, c = speaker_key(r["corpus"], r["speaker"])
    s = split["corpora"].get(g)
    if s is None:
        return None
    return "cal" if c in s["cal"] else "test" if c in s["test"] else None


def padded_spans(rows):
    """Per row (start, end) padded by min(MAX_PAD, half gap to neighbours in the same audio)."""
    by_audio = defaultdict(list)
    for k, r in enumerate(rows):
        by_audio[r["audio"]].append(k)
    spans = [None] * len(rows)
    for ks in by_audio.values():
        ks.sort(key=lambda k: rows[k]["start"])
        for j, k in enumerate(ks):
            r = rows[k]
            prev_end = rows[ks[j - 1]]["end"] if j else None
            next_start = rows[ks[j + 1]]["start"] if j + 1 < len(ks) else None
            lead = MAX_PAD if prev_end is None else max(0.0, min(MAX_PAD, (r["start"] - prev_end) / 2))
            tail = MAX_PAD if next_start is None else max(0.0, min(MAX_PAD, (next_start - r["end"]) / 2))
            spans[k] = (max(0.0, r["start"] - lead), r["end"] + tail)
    return spans


def read_wav16(path):
    rate, x = wavfile.read(REPO / path if not Path(path).is_absolute() else path)
    x = x.astype(np.float32) / (32768 if x.dtype == np.int16 else 2 ** 31 if x.dtype == np.int32 else 1)
    if x.ndim > 1:
        x = x.mean(1)
    if rate != 16000:
        g = math.gcd(rate, 16000)
        x = resample_poly(x, 16000 // g, rate // g).astype(np.float32)
    return x


def extract(rows, spans):
    """Return {id: float32 16 kHz segment}; rows must carry 'id'. Reads each recording once."""
    by_audio = defaultdict(list)
    for r, s in zip(rows, spans):
        by_audio[r["audio"]].append((r, s))
    out = {}
    for n, (path, items) in enumerate(sorted(by_audio.items())):
        x = read_wav16(path)
        for r, (a, b) in items:
            seg = x[int(a * 16000):min(len(x), int(b * 16000))]
            out[r["id"]] = seg.astype(np.float32)
        if n % 25 == 0:
            print(f"  {n + 1}/{len(by_audio)} recordings", flush=True)
    return out


def build_cache(name):
    CACHE.mkdir(parents=True, exist_ok=True)
    if name in ("cal", "test"):
        split = load_split()
        rows = [r for r in read_rows(CLEAN) if r["corpus"] != "torrington-eaton-nwr"]
        all_rows = rows
        keep = [partition_of(r, split) == name for r in rows]
    elif name == "gfta":
        all_rows = rows = read_rows(("percept-gfta",))
        keep = [True] * len(rows)
    else:
        raise SystemExit(f"unknown cache {name}")
    spans_all = padded_spans(all_rows)
    rows = [dict(r, id=f"{r['corpus']}:{r['utt']}") for r, k in zip(all_rows, keep) if k]
    spans = [s for s, k in zip(spans_all, keep) if k]
    for r, (a, b) in zip(rows, spans):
        r["seg_start"], r["seg_end"] = round(a, 3), round(b, 3)
        r["actual_phones"] = actual_phones(r.get("actual_ipa"))
    audio = extract(rows, spans)
    with (CACHE / f"{name}.jsonl").open("w") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    np.savez(CACHE / f"{name}-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
    stats = {"rows": len(rows), "speakers": len({r["speaker"] for r in rows}),
             "hours": round(sum(len(v) for v in audio.values()) / 16000 / 3600, 3),
             "targets": Counter(t["verdict"] for r in rows for t in r["targets"]),
             "by_corpus": Counter(r["corpus"] for r in rows),
             "actual_unmapped": sum(r["actual_phones"] is None for r in rows)}
    print(name, json.dumps(stats))
    (CACHE / f"{name}-stats.json").write_text(json.dumps(stats, indent=2) + "\n")


def train_manifests(ocsc_hours, seed=11):
    """GFTA actual-phone rows (from the gfta cache) and an OCSC subsample (canonical labels)."""
    CACHE.mkdir(parents=True, exist_ok=True)
    rows = [json.loads(l) for l in (CACHE / "gfta.jsonl").read_text().splitlines()]
    excluded = gfta_excluded()
    n_ex = sum(excluded(r) for r in rows)
    rows = [r for r in rows if not excluded(r)]
    print("gfta rows excluded (reserved PERCEPT-R ids, PreKHistorySSD, adults)", n_ex,
          "speakers kept", len({r["speaker"] for r in rows}))
    n_bad = 0
    with (CACHE / "gfta-actual-extra.jsonl").open("w") as f:
        for r in rows:
            if not r["actual_phones"]:
                n_bad += 1
                continue
            f.write(json.dumps({"id": r["id"], "audio": r["audio"], "speaker": r["speaker"],
                                "phones": r["actual_phones"], "cache": "gfta"}) + "\n")
    print("gfta actual rows", len(rows) - n_bad, "dropped (unmapped actual IPA)", n_bad)
    # Oversampled variant: words whose transcription contains a consonant error appear 3x.
    from .labels import truth
    n_err = 0
    with (CACHE / "gfta-actual-errx3-extra.jsonl").open("w") as f:
        for r in rows:
            if not r["actual_phones"]:
                continue
            base = {"id": r["id"], "audio": r["audio"], "speaker": r["speaker"], "phones": r["actual_phones"],
                    "cache": "gfta"}
            f.write(json.dumps(base) + "\n")
            if any(truth(r, t)[0] != "correct" for t in r["targets"] if t["expected"] != "ER"):
                n_err += 1
                for k in (2, 3):
                    f.write(json.dumps({**base, "id": f"{r['id']}#{k}"}) + "\n")
    print("gfta words with a consonant error (oversampled x3)", n_err)
    if ocsc_hours <= 0 or (CACHE / "ocsc-sub-extra.jsonl").exists():
        return
    rng = random.Random(seed)
    ocsc = [json.loads(l) for l in (MANIFESTS / "ocsc_words.jsonl").read_text().splitlines()]
    ocsc = [r for r in ocsc if 0.5 <= r["end"] - r["start"] <= 8.0]
    by_spk = defaultdict(list)
    for r in ocsc:
        by_spk[r["speaker"]].append(r)
    budget = ocsc_hours * 3600 / len(by_spk)
    chosen = []
    for spk in sorted(by_spk):
        items = by_spk[spk][:]
        rng.shuffle(items)
        acc = 0.0
        for r in items:
            if acc >= budget:
                break
            chosen.append(r)
            acc += r["end"] - r["start"]
    for r in chosen:
        r["id"] = f"ocsc:{r['utt']}"
    spans = padded_spans(chosen)
    audio = extract(chosen, spans)
    np.savez(CACHE / "ocsc-sub-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
    with (CACHE / "ocsc-sub-extra.jsonl").open("w") as f:
        for r in chosen:
            f.write(json.dumps({"id": r["id"], "audio": r["audio"], "speaker": r["speaker"],
                                "phones": r["phones"], "cache": "ocsc-sub"}) + "\n")
    print("ocsc rows", len(chosen), "speakers", len(by_spk),
          "hours", round(sum(len(v) for v in audio.values()) / 16000 / 3600, 2))


def load_cache(name):
    rows = [json.loads(l) for l in (CACHE / f"{name}.jsonl").read_text().splitlines()]
    if name == "gfta":
        excluded = gfta_excluded()
        rows = [r for r in rows if not excluded(r)]
    with np.load(CACHE / f"{name}-audio.npz") as d:
        audio = {k.replace("__", ":"): d[k] for k in d.files}
    return rows, audio


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("split")
    c = sub.add_parser("cache"); c.add_argument("name")
    t = sub.add_parser("train-manifests"); t.add_argument("--ocsc-hours", type=float, default=4.0)
    a = ap.parse_args()
    if a.cmd == "split":
        make_split_v2()
    elif a.cmd == "cache":
        if a.name == "test" and (CACHE / "test.jsonl").exists():
            raise SystemExit("TEST cache already built; it is read once at the end")
        build_cache(a.name)
    else:
        train_manifests(a.ocsc_hours)


if __name__ == "__main__":
    main()
