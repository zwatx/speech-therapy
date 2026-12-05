"""Phase-4 diagnostic item sets (weak sounds). Each set is a cache of single-word requests.

    python -m cadence_model.p4data tts        # app TTS clips, every practice entry (proxy for "correct")
    python -m cadence_model.p4data uxtd       # UltraSuite UXTD typically developing children (canonical)
    python -m cadence_model.p4data so-adult   # SpeechOcean762 author-TRAIN adults (>= 18), rater votes
    python -m cadence_model.p4data arctic     # CMU ARCTIC native adults, pseudo-word chunks (automatic labels)

Output: ``work/cadence-rebuild-20261204/phase4/cache/<set>.jsonl`` (rows) and ``<set>-audio.npz``.
Row: id, set, speaker, age, word, pronunciation (ARPAbet, no stress), targets [{index, expected,
truth}], where truth is correct | error | ambiguous. ``tts``, ``uxtd`` and ``arctic`` have no
human ratings: every target is labelled "correct" as a proxy (dictionary/automatic labels); they
measure acceptance only, never false clears. The TTS clips are a diagnostic, never training data.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import re
import subprocess
import tempfile

import numpy as np

from .phones import CONSONANTS, normalize_arpabet
from .talkbank import read_wav16

REPO = Path(__file__).resolve().parents[2]
P4 = REPO / "work/cadence-rebuild-20261204/phase4"
CACHE = P4 / "cache"
APP = REPO / "apps/cadence"
MANIFESTS = REPO / "work/cadence-rebuild-20261204/data/manifests"
ARCTIC = REPO / "research/audio-head/outputs/cmu-arctic-v1"


SALT = "cadence-phase4:"


def halves(speaker_ages):
    """Speakers -> 'train' | 'eval', decided before any phase-4 model output: within age bands
    (<9, 9-12, 13-17, >=18), speakers sorted by sha256(SALT + id) alternate train/eval."""
    import hashlib
    bands = defaultdict(list)
    for spk, age in speaker_ages.items():
        band = "na" if age is None else "<9" if age < 9 else "9-12" if age < 13 else "13-17" if age < 18 else "18+"
        bands[band].append(spk)
    side = {}
    for _, spks in sorted(bands.items()):
        for k, s in enumerate(sorted(spks, key=lambda s: hashlib.sha256((SALT + s).encode()).hexdigest())):
            side[s] = "train" if k % 2 == 0 else "eval"
    return side


def save(name, rows, audio):
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / f"{name}.jsonl").open("w") as f:
        for r in rows:
            f.write(json.dumps(r) + "\n")
    np.savez(CACHE / f"{name}-audio.npz", **{k.replace(":", "__"): v.astype(np.float32) for k, v in audio.items()})
    tg = [t for r in rows for t in r["targets"]]
    print(json.dumps({"set": name, "words": len(rows), "targets": len(tg),
                      "speakers": len({r["speaker"] for r in rows}),
                      "truth": {k: sum(t["truth"] == k for t in tg) for k in ("correct", "error", "ambiguous")}}))


def load(name):
    rows = [json.loads(l) for l in (CACHE / f"{name}.jsonl").read_text().splitlines()]
    with np.load(CACHE / f"{name}-audio.npz") as d:
        audio = {k.replace("__", ":"): d[k] for k in d.files}
    return rows, audio


# ----------------------------------------------------------------------------------- app library
def app_entries():
    """(word, phones, target_index, sound_id) for every practice entry, parsed from the app source
    with the same rule as WordLibrary.targetIndex (first pronunciation)."""
    vocab = (APP / "Sources/Content/PracticeVocabulary.swift").read_text()
    sounds = dict(re.findall(r'id:\s*"([a-z-]+)",\s*phone:\s*"([A-Z]+)"',
                             (APP / "Sources/Domain/Sound.swift").read_text()))
    out = []
    for word, _src, prons, keys in re.findall(r'\("([^"]+)", "([^"]+)", "([A-Z /]+)", "([a-z:\- ]+)"\)', vocab):
        phones = prons.split("/")[0].split()
        for key in keys.split():
            sid, pos = key.split(":")
            phone = sounds[sid]
            if pos == "beginning":
                idx = 0 if phones[0] == phone else None
            elif pos == "end":
                idx = len(phones) - 1 if phones[-1] == phone else None
            else:
                idx = next((k for k in range(1, len(phones) - 1) if phones[k] == phone), None) \
                    if len(phones) > 2 else None
            if idx is not None:
                out.append((word, phones, idx, sid, pos))
    return out


def decode_m4a(path):
    with tempfile.TemporaryDirectory() as d:
        wav = Path(d) / "x.wav"
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(path), str(wav)],
                       check=True, capture_output=True)
        return read_wav16(wav)


def build_tts():
    entries = app_entries()
    by_word = defaultdict(list)
    for word, phones, idx, sid, pos in entries:
        by_word[word].append((phones, idx, sid, pos))
    rows, audio = [], {}
    for word, ents in sorted(by_word.items()):
        clip = APP / "Resources/Speech" / f"word-{word.replace(' ', '-')}.m4a"
        if not clip.exists():
            print("missing clip", word)
            continue
        rid = f"tts:{word}"
        audio[rid] = decode_m4a(clip)
        phones = ents[0][0]
        targets = [{"index": idx, "expected": phones[idx], "truth": "correct", "sound": sid, "position": pos}
                   for _, idx, sid, pos in ents if phones[idx] in CONSONANTS]
        rows.append({"id": rid, "set": "tts", "speaker": "kokoro-af_heart", "age": None, "word": word,
                     "pronunciation": phones, "targets": targets})
    print("app entries", len(entries))
    save("tts", rows, audio)


# ----------------------------------------------------------------------------------------- UXTD
def all_consonant_targets(pron, truth="correct"):
    return [{"index": k, "expected": p, "truth": truth} for k, p in enumerate(pron) if p in CONSONANTS]


def build_uxtd():
    rows, audio, cache = [], {}, {}
    for l in (MANIFESTS / "ultrasuite_uxtd_words.jsonl").read_text().splitlines():
        m = json.loads(l)
        pron = [normalize_arpabet(p) for p in m["pronunciations"][0]]
        if len(pron) < 2 or not any(p in CONSONANTS for p in pron):
            continue
        if m["audio"] not in cache:
            cache = {m["audio"]: read_wav16(m["audio"])}  # manifest is grouped by recording
        x = cache[m["audio"]]
        s, e = max(0.0, m["start"] - 0.1), m["end"] + 0.1
        rid = f"uxtd:{m['utt']}:{m['word_index']}"
        audio[rid] = x[int(s * 16000):int(e * 16000)]
        rows.append({"id": rid, "set": "uxtd", "speaker": m["speaker"], "age": round(m["age"], 2),
                     "word": m["word"], "pronunciation": pron, "targets": all_consonant_targets(pron)})
    save("uxtd", rows, audio)


# ---------------------------------------------------------------------------------- SO adults
def build_so_adult():
    """SpeechOcean762 author-TRAIN adults (age >= 18), cut into words exactly like phase 3."""
    from . import speechocean as so
    from .infer import load_models, logprobs
    from .p2eval import quantize
    data = so.COHORT.read_bytes()
    import hashlib
    if hashlib.sha256(data).hexdigest() != so.COHORT_SHA:
        raise SystemExit("SpeechOcean position cohort changed")
    c = json.loads(data)
    if c["authorPartition"] != "train" or c["authorTestObjectsDecoded"] is not False:
        raise SystemExit("cohort is not the TRAIN-only frozen cohort")
    clips = {x["id"]: x for x in c["clips"] if x["age"] >= 18}
    by_word = defaultdict(list)
    for r in c["rows"]:
        if r["clipId"] in clips:
            by_word[(r["clipId"], r["wordIndex"])].append(r)
    bundle = REPO / "work/cadence-rebuild-20261204/model/bundle-v3-positive"
    meta = json.loads((bundle / "bundle.json").read_text())
    models = load_models(",".join(str((bundle / p).resolve()) for p in meta["models"]))
    ids = sorted(clips)
    rows, audio = [], {}
    for b in range(0, len(ids), 32):
        batch = ids[b:b + 32]
        xs = [quantize(read_wav16(clips[i]["audioPath"])) for i in batch]
        for cid, x, lp in zip(batch, xs, logprobs(models, xs)):
            cl = clips[cid]
            words = [[normalize_arpabet(p) for p in w["phones"]] for w in cl["words"]]
            for wi, (w, (s, e)) in enumerate(zip(words, so.word_spans(lp, words))):
                tg = by_word.get((cid, wi))
                if not tg or len(w) < 2:
                    continue
                targets = [{"index": r["phoneIndex"], "expected": normalize_arpabet(r["canonicalRaw"]),
                            "truth": so.truth_of(r["raterCounts"]), "rater_counts": r["raterCounts"]}
                           for r in sorted(tg, key=lambda r: r["phoneIndex"])
                           if normalize_arpabet(r["canonicalRaw"]) in CONSONANTS
                           and w[r["phoneIndex"]] == normalize_arpabet(r["canonicalRaw"])]
                if not targets:
                    continue
                rid = f"so:{cid}:{wi}"
                audio[rid] = x[int(s * 16000):int(e * 16000)]
                rows.append({"id": rid, "set": "so-adult", "speaker": f"so-{cl['speakerId']}", "age": cl["age"],
                             "word": cl["words"][wi]["text"].lower(), "pronunciation": w, "targets": targets})
        print(f"  {min(b + 32, len(ids))}/{len(ids)} clips", flush=True)
    save("so-adult", rows, audio)


# -------------------------------------------------------------------------------- CMU ARCTIC
ARCTIC_MAP = {"ax": "AH", "pau": None, "ssil": None, "h#": None}


def build_arctic(half=2):
    """Native adult read speech. CMU ARCTIC has no word boundaries in this subset, so each
    consonant becomes a pseudo-word: the target with up to ``half`` phones on each side (no pause),
    cut from the automatic phone times with 60 ms margins. Labels are automatic alignments."""
    m = json.loads((ARCTIC / "manifest.json").read_text())
    rows, audio = [], {}
    for it in m["items"]:
        x = read_wav16(ARCTIC / it["audioPath"])
        segs, prev = [], 0.0
        for line in (ARCTIC / it["alignmentPath"]).read_text().splitlines():
            parts = line.split()
            if len(parts) != 3:
                continue
            end, ph = float(parts[0]), parts[2].lower()
            p = ARCTIC_MAP.get(ph, ph.upper())
            segs.append((prev, end, p))
            prev = end
        spk = it["id"].split("-")[1]
        for k, (s, e, p) in enumerate(segs):
            if p not in CONSONANTS:
                continue
            lo, hi = k, k
            while lo - 1 >= 0 and k - (lo - 1) <= half and segs[lo - 1][2]:
                lo -= 1
            while hi + 1 < len(segs) and (hi + 1) - k <= half and segs[hi + 1][2]:
                hi += 1
            pron = [normalize_arpabet(q[2]) for q in segs[lo:hi + 1]]
            if len(pron) < 3:
                continue
            a, b = max(0.0, segs[lo][0] - 0.06), segs[hi][1] + 0.06
            rid = f"arctic:{it['id']}:{k}"
            audio[rid] = x[int(a * 16000):int(b * 16000)]
            rows.append({"id": rid, "set": "arctic", "speaker": f"arctic-{spk}", "age": None,
                         "word": "-".join(pron).lower(), "pronunciation": pron,
                         "targets": [{"index": k - lo, "expected": p, "truth": "correct"}]})
    save("arctic", rows, audio)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("set", choices=["tts", "uxtd", "so-adult", "arctic"])
    a = ap.parse_args()
    {"tts": build_tts, "uxtd": build_uxtd, "so-adult": build_so_adult, "arctic": build_arctic}[a.set]()


if __name__ == "__main__":
    main()
