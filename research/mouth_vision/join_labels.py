"""Join manual sheet labels with the sheet index and the (hidden) sampling key.

    python -I join_labels.py <labels-dir> <sheet-index.tsv> <key.tsv> <out manual.tsv>

<labels-dir>/sheet-NNN.txt: whitespace-separated `cell:code` tokens (any line layout), e.g.
`0:UL 1:C 2:- 3:ULT? 4:X`. Every cell on a labelled sheet must have a code.
"""

import pathlib
import re
import sys

from collections import Counter

VALID = re.compile(r"^(X|-|([ULTBFCR]\??)+)$")


def main() -> None:
    labels_dir, index_path, key_path, out_path = map(pathlib.Path, sys.argv[1:5])
    index = {}
    for line in index_path.read_text().splitlines():
        if line:
            sheet, cell, crop = line.split("\t")
            index[(int(sheet), int(cell))] = crop
    key = {}
    lines = key_path.read_text().splitlines()
    head = lines[0].split("\t")
    for line in lines[1:]:
        if line:
            r = dict(zip(head, line.split("\t")))
            key[r["crop"]] = r
    rows = []
    for f in sorted(labels_dir.glob("sheet-*.txt")):
        sheet = int(f.stem.split("-")[1])
        cells = {}
        for tok in f.read_text().split():
            cell, code = tok.split(":", 1)
            assert VALID.match(code), f"{f.name}: bad code {tok}"
            assert int(cell) not in cells, f"{f.name}: duplicate cell {cell}"
            cells[int(cell)] = code
        expected = sorted(c for (s, c) in index if s == sheet)
        assert sorted(cells) == expected, f"{f.name}: cells {sorted(set(expected) ^ set(cells))} missing/extra"
        for cell, code in sorted(cells.items()):
            crop = index[(sheet, cell)]
            k = key[crop]
            rows.append([crop, code, k["split"], k["talker"], k["viseme"], str(sheet), str(cell)])
    out_path.write_text("crop\tcode\tsplit\ttalker\tviseme\tsheet\tcell\n" + "\n".join("\t".join(r) for r in rows) + "\n")
    print(f"{len(rows)} labelled crops:", dict(Counter(r[2] for r in rows)))
    letters = Counter()
    for r in rows:
        for ch in set(re.sub(r".\?", "", r[1])):
            letters[(r[2], ch)] += 1
    for split in ("train", "val", "test"):
        print(split, {ch: letters[(split, ch)] for ch in "ULTBFCRX"})


if __name__ == "__main__":
    main()
