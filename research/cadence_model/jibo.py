"""Build generic manifests and an audio cache for JIBO TRAIN-outer, TRAIN-inner and DEV.

TEST lines of the frozen manifest are filtered by their serialized split key before
JSON decoding and are never read. Usage:

    python -m cadence_model.jibo <workspace>/cache
"""
import hashlib
import json
from pathlib import Path
import sys

import numpy as np

from child_ctc_transfer.data import load_split, inner_children, load_samples, check_disjoint
from .lexicon import canonical_for, target_labels, FUNCTION_WORDS
from .phones import ipa_to_phones, CONSONANTS

AUDIO_HEAD = Path(__file__).resolve().parents[1] / "audio-head"
MANIFEST = AUDIO_HEAD / "outputs/mdd_v1/stage-c/manifest.jsonl"


def raw_rows(partition):
    prefix = f'"split": "{partition}"'
    rows = {}
    with MANIFEST.open() as stream:
        for line in stream:
            if prefix not in line:
                continue
            row = json.loads(line)
            assert row["split"] == partition
            rows[row["id"]] = row
    return rows


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    train, dev = load_split("train"), load_split("dev")
    check_disjoint(train, dev)
    inner = inner_children(train)
    raws = {**raw_rows("train"), **raw_rows("dev")}
    groups = {"train_outer": [c for c in train if c.child not in inner],
              "inner": [c for c in train if c.child in inner], "dev": dev}
    stats = {}
    for name, clips in groups.items():
        records, audio = [], {}
        oov = 0
        for clip in clips:
            raw = raws[clip.id]["raw"]
            words = raw["orthographic_text_normalized"].split()
            phonetic = raw["phonetic_text_normalized"]
            actual_words = [ipa_to_phones(w)[0] for w in phonetic.split()]
            phones, unknown = ipa_to_phones(phonetic)
            if unknown:
                raise ValueError(f"unknown symbols in admitted clip {clip.id}: {unknown}")
            broad_check = ["T" if p == "DX" else p for p in phones]
            if tuple(broad_check) != clip.phones:
                raise ValueError(f"re-tokenization differs from frozen phones for {clip.id}")
            record = {"id": clip.id, "corpus": "jibo", "speaker": clip.child, "split": name,
                      "task": clip.task, "audio": str(clip.audio), "start": clip.start / 16000,
                      "end": clip.stop / 16000, "phones": phones, "words": words,
                      "phonetic": phonetic, "inexact": raw.get("inexact_transcription", False)}
            canon = canonical_for(words, actual_words)
            if canon is None:
                oov += 1
                record["canonical"] = None
            else:
                cphones, owners = canon
                labels = target_labels(cphones, phones)
                record["canonical"] = cphones
                record["owners"] = owners
                record["targets"] = [
                    {"index": i, "phone": p, "word": words[owners[i]],
                     "function_word": words[owners[i]] in FUNCTION_WORDS,
                     "label": labels[i][0], "heard": labels[i][1]}
                    for i, p in enumerate(cphones) if p in CONSONANTS]
            records.append(record)
            audio[clip.id] = load_samples(clip)
        with (out / f"{name}.jsonl").open("w") as stream:
            for record in records:
                stream.write(json.dumps(record, ensure_ascii=False) + "\n")
        np.savez(out / f"{name}-audio.npz", **{k.replace(":", "__"): v for k, v in audio.items()})
        targets = [t for r in records if r.get("canonical") for t in r["targets"]]
        stats[name] = {
            "clips": len(records), "children": len({r["speaker"] for r in records}),
            "hours": round(sum(len(a) for a in audio.values()) / 16000 / 3600, 3),
            "oov_clips": oov, "targets": len(targets),
            "content_targets": sum(not t["function_word"] for t in targets),
            "labels_all": {k: sum(t["label"] == k for t in targets) for k in ("correct", "substitution", "deletion")},
            "labels_content": {k: sum(t["label"] == k and not t["function_word"] for t in targets)
                               for k in ("correct", "substitution", "deletion")},
        }
        print(name, stats[name], flush=True)
    (out / "stats.json").write_text(json.dumps(stats, indent=2) + "\n")


def load_manifest(path):
    return [json.loads(line) for line in Path(path).read_text().splitlines() if line]


def load_audio(path):
    with np.load(path) as data:
        return {k.replace("__", ":"): data[k] for k in data.files}


if __name__ == "__main__":
    build(Path(sys.argv[1]))
