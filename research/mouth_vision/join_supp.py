"""Join supplement answers (scoped to T, B, F) into manual-label rows.

    python -I join_supp.py <labels-dir> <out.tsv>

Reads <labels-dir>/sheets-S/sheet-index.tsv, supp-key.tsv and supp/sheet-NNN.txt (lines
`F: ...`, `F?: ...`, `T: ...`, `T?: ...`, `B: ...`, `B?: ...`). Produces codes in which the
unscoped labels (U, L, C, R) are masked with `?`, so they don't count in training or evaluation.
`B` implies `T`.
"""

import pathlib
import sys


def main() -> None:
    labels, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    index = {}
    for line in (labels / "sheets-S" / "sheet-index.tsv").read_text().splitlines():
        if line:
            s, c, crop = line.split("\t")
            index[(int(s), int(c))] = crop
    key = {}
    lines = (labels / "supp-key.tsv").read_text().splitlines()
    head = lines[0].split("\t")
    for line in lines[1:]:
        r = dict(zip(head, line.split("\t")))
        key[r["crop"]] = r
    answers: dict[str, dict[str, str]] = {crop: {} for crop in index.values()}
    sheets = sorted((labels / "supp").glob("sheet-*.txt"))
    done = {int(f.stem.split("-")[1]) for f in sheets}
    for f in sheets:
        s = int(f.stem.split("-")[1])
        for line in f.read_text().splitlines():
            tag, _, cells = line.partition(":")
            for c in cells.split():
                crop = index[(s, int(c))]
                letter = tag.strip()[0]
                state = "unsure" if tag.strip().endswith("?") else "yes"
                if answers[crop].get(letter) != "yes":
                    answers[crop][letter] = state
    rows = []
    for (s, c), crop in sorted(index.items()):
        if s not in done:
            continue
        a = answers[crop]
        if a.get("B") == "yes":
            a["T"] = "yes"
        code = "U?L?C?R?"
        for letter in "TBF":
            if a.get(letter) == "yes":
                code += letter
            elif a.get(letter) == "unsure":
                code += letter + "?"
        k = key[crop]
        rows.append([crop, code, k["split"], k["talker"], k["viseme"], f"S{s}", str(c)])
    out.write_text("crop\tcode\tsplit\ttalker\tviseme\tsheet\tcell\n" + "\n".join("\t".join(r) for r in rows) + "\n")
    import collections
    cnt = collections.Counter()
    for r in rows:
        for letter in "TBF":
            if letter in r[1] and letter + "?" not in r[1]:
                cnt[(r[2], letter)] += 1
    print(len(rows), {k: cnt[k] for k in sorted(cnt)})


if __name__ == "__main__":
    main()
