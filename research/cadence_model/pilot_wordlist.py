"""Build the preregistered words from the app's pinned CMUdict rows."""
import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PILOT = ROOT / "work/cadence-rebuild-20261204/pilot"
SOURCE = ROOT / "apps/cadence/Sources/Content/PracticeVocabulary.swift"
# Familiar concrete words, fixed before scoring, in S then Z position order.
CELLS = ["sun sock soap", "basket pencil pizza", "bus mouse ice",
         "zoo zip zero", "music lizard raisin", "cheese nose toes"]
GUARDS = ["sand", "peas"]
ANCHORS = ["seal", "castle", "goose", "zebra", "easy", "bees", "soup", "zipper"]


def position(index, length):
    return "initial" if index == 0 else "final" if index == length - 1 else "medial"


def generate(source=SOURCE):
    rows = dict(re.findall(r'^    \("([^"]+)", "[^"]+", "([^"]+)", "[^"]+"\),?$', source.read_text(), re.M))

    def entry(word):
        variants = [v.split() for v in rows[word].split("/")]
        targets = []
        for phones in variants:
            indices = [i for i, phone in enumerate(phones) if phone in ("S", "Z")]
            if len(indices) != 1:
                raise ValueError(f"{word}: ambiguous target")
            i = indices[0]
            targets.append((phones[i], position(i, len(phones))))
        if len(set(targets)) != 1:
            raise ValueError(f"{word}: position varies")
        phones = variants[0]
        phone, pos = targets[0]
        return dict(word=word, pronunciation=phones, target_index=phones.index(phone),
                    target_phone=phone, position=pos)

    cells = [s.split() for s in CELLS]
    plans = []
    for k, pair in enumerate("ABC"):
        # Two of each phone per visit; rotate which position is repeated.
        for visit in (1, 2):
            words = []
            for offset, base in ((0, 0), (1, 3), (1, 0), (2, 3)):
                cell = base + (k + offset + visit - 1) % 3
                words.append(cells[cell][(k + visit - 1) % 3])
            plans.append(dict(plan_id=pair, visit=visit, words=words))
    return dict(schema="cadence-pilot-words/1", list_id="sz-pilot-v1",
                words=[entry(w) for cell in cells for w in cell], visit_plans=plans,
                guard_words=list(map(entry, GUARDS)), anchor_words=list(map(entry, ANCHORS)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.write_text(json.dumps(generate(), indent=2) + "\n")
