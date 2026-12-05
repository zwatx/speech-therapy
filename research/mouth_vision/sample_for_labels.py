"""Stratified sample of crops for manual labelling.

Stratifies by weak viseme class (from the alignment) so rare visible states (tongue between
teeth, lip under teeth) get enough examples, spreads picks across talkers and videos, and
shuffles all splits together so labelling criteria are applied the same way to train, val and
test. The labeller views only the shuffled sheets, never the key.

    python -I sample_for_labels.py <frames.tsv> <out-dir>
"""

import collections
import pathlib
import random
import sys

SEED = 20261205
PER_SPLIT = {"test": 1104, "val": 480, "train": 1632}
MIX = {
    "dental": 0.18, "labiodental": 0.15, "bilabial": 0.12, "rounded": 0.12, "open": 0.12,
    "spread": 0.10, "lateral": 0.08, "other": 0.08, "sil": 0.05,
}
MIN_GAP = 3  # frames between picks in one video


def main() -> None:
    frames_path, out_dir = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    out_dir.mkdir(parents=True, exist_ok=True)
    rng = random.Random(SEED)
    lines = frames_path.read_text().splitlines()
    head = lines[0].split("\t")
    rows = [dict(zip(head, l.split("\t"))) for l in lines[1:] if l]
    pool: dict[tuple, dict[str, list]] = collections.defaultdict(lambda: collections.defaultdict(list))
    for r in rows:
        if r["visibility"] not in ("clear", "geometry_only") or r["viseme"] == "NA" or r["split"] == "none":
            continue
        if not 0.15 <= float(r["phone_pos"]) <= 0.85 and float(r["phone_dur"]) >= 0.125:
            continue
        pool[(r["split"], r["viseme"])][r["talker"]].append(r)
    picked: list[dict] = []
    for split, n in PER_SPLIT.items():
        taken: dict[str, list[int]] = collections.defaultdict(list)
        for vis, share in MIX.items():
            want = round(n * share)
            by_talker = pool[(split, vis)]
            talkers = sorted(by_talker)
            for t in talkers:
                rng.shuffle(by_talker[t])
            got = 0
            idle = 0
            i = 0
            while got < want and idle < len(talkers):
                t = talkers[i % len(talkers)]
                i += 1
                cands = by_talker[t]
                choice = None
                while cands:
                    r = cands.pop()
                    f = int(r["frame"])
                    if all(abs(f - g) >= MIN_GAP for g in taken[r["video"]]):
                        choice = r
                        break
                if choice is None:
                    idle += 1
                    continue
                idle = 0
                taken[choice["video"]].append(int(choice["frame"]))
                picked.append(choice)
                got += 1
            print(f"{split:5s} {vis:12s} want {want:4d} got {got:4d}")
    rng.shuffle(picked)
    (out_dir / "to-label.txt").write_text("\n".join(r["crop"] for r in picked) + "\n")
    (out_dir / "key.tsv").write_text(
        "crop\tsplit\ttalker\tviseme\tphone\n"
        + "\n".join(f"{r['crop']}\t{r['split']}\t{r['talker']}\t{r['viseme']}\t{r['phone']}" for r in picked)
        + "\n"
    )
    print("total", len(picked))


if __name__ == "__main__":
    main()
