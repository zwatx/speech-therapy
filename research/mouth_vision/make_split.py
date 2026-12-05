"""Talker-disjoint split for Lombard GRID (fixed before any labelling or training).

Talkers 2-55 (talker 1 was discarded by the publisher). Genders are from the publisher's
download table. Pairs that read the same sentence list (6/29 and 25/26) stay in one split.

    python -I make_split.py <out.json>
"""

import json
import random
import sys

GENDER = dict(
    (int(k), v)
    for k, v in (
        pair.split(":")
        for pair in (
            "2:M 3:M 4:M 5:M 6:F 7:F 8:F 9:M 10:F 11:F 12:M 13:F 14:M 15:F 16:F 17:F 18:M 19:F "
            "20:M 21:F 22:M 23:F 24:F 25:F 26:F 27:F 28:F 29:F 30:M 31:F 32:F 33:F 34:F 35:F "
            "36:F 37:F 38:M 39:M 40:F 41:F 42:F 43:M 44:F 45:F 46:M 47:M 48:M 49:M 50:M 51:M "
            "52:M 53:M 54:M 55:M"
        ).split()
    )
)
PAIRS = [(6, 29), (25, 26)]
SEED = 20261204
N_TEST = {"F": 5, "M": 5}
N_VAL = {"F": 3, "M": 3}


def main() -> None:
    rng = random.Random(SEED)
    paired = {b for _, b in PAIRS}
    units = [[t] for t in sorted(GENDER) if t not in paired]
    for a, b in PAIRS:
        units = [u for u in units if u != [a]] + [[a, b]]
    split = {"train": [], "val": [], "test": []}
    for gender in ("F", "M"):
        singles = [u for u in units if GENDER[u[0]] == gender and len(u) == 1]
        rng.shuffle(singles)
        test = singles[: N_TEST[gender]]
        val = singles[N_TEST[gender] : N_TEST[gender] + N_VAL[gender]]
        split["test"] += [t for u in test for t in u]
        split["val"] += [t for u in val for t in u]
    taken = set(split["test"]) | set(split["val"])
    split["train"] = sorted(t for t in GENDER if t not in taken)
    out = {k: [f"s{t}" for t in sorted(v)] for k, v in split.items()}
    out["seed"] = SEED
    out["note"] = (
        "Talker-disjoint. Paired sentence lists (6/29, 25/26) kept in train. All adults; "
        "no child data."
    )
    json.dump(out, open(sys.argv[1], "w"), indent=1)
    print({k: len(v) for k, v in out.items() if isinstance(v, list)})


if __name__ == "__main__":
    main()
