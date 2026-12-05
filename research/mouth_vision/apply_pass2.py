"""Apply pass-2 focused answers (F and B) to the pass-1 manual labels.

    python -I apply_pass2.py <manual.tsv> <labels-dir> <out.tsv>

<labels-dir>/pass2-F/sheet-NNN.txt and pass2-B/sheet-NNN.txt hold `yes: i j ...` and
`unsure: i j ...` lines indexing cells of sheets-F / sheets-B (index TSVs alongside).
For every crop shown in a pass, the letter is removed from the pass-1 code and re-added as
`X` (yes) or `X?` (unsure). `B` yes also implies `T`.
"""

import pathlib
import re
import sys


def load_pass(labels: pathlib.Path, name: str) -> dict[str, str]:
    index = {}
    for line in (labels / f"sheets-{name}" / "sheet-index.tsv").read_text().splitlines():
        if line:
            s, c, crop = line.split("\t")
            index[(int(s), int(c))] = crop
    shown = {crop: "no" for crop in index.values()}
    for f in sorted((labels / f"pass2-{name}").glob("sheet-*.txt")):
        s = int(f.stem.split("-")[1])
        for line in f.read_text().splitlines():
            kind, _, cells = line.partition(":")
            for c in cells.split():
                shown[index[(s, int(c))]] = kind.strip()
    return shown


def main() -> None:
    manual, labels, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
    lines = manual.read_text().splitlines()
    head = lines[0].split("\t")
    passes = {"F": load_pass(labels, "F"), "B": load_pass(labels, "B")}
    out_lines = [lines[0]]
    counts = {}
    for line in lines[1:]:
        r = dict(zip(head, line.split("\t")))
        code = r["code"]
        for letter, shown in passes.items():
            if r["crop"] not in shown:
                continue
            code = re.sub(letter + r"\??", "", code)
            ans = shown[r["crop"]]
            if ans == "yes":
                code += letter
                if letter == "B" and "T" not in code:
                    code += "T"
                if letter == "F":
                    code = code.replace("C?", "").replace("C", "")
            elif ans == "unsure":
                code += letter + "?"
            counts[(letter, ans, r["split"])] = counts.get((letter, ans, r["split"]), 0) + 1
        if code in ("", "?"):
            code = "-"
        if code != "-" and code.startswith("-") and len(code) > 1:
            code = code[1:]
        r["code"] = code
        out_lines.append("\t".join(r[h] for h in head))
    out.write_text("\n".join(out_lines) + "\n")
    for k in sorted(counts):
        print(k, counts[k])


if __name__ == "__main__":
    main()
