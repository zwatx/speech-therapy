"""Contact sheets of mouth crops with index numbers, for viewing and manual labelling.

Run with `python -I` (crops derive from downloaded, untrusted video).

    python -I contact_sheet.py <crop-root> <list.txt> <out-prefix> [--cols 8 --rows 5 --cell 144]

<list.txt> has one crop path (relative to <crop-root>) per line. Writes <out-prefix>-NNN.png
and <out-prefix>-index.tsv mapping (sheet, cell) -> crop path.
"""

import argparse
import pathlib

from PIL import Image, ImageDraw, ImageFont


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("root")
    ap.add_argument("list")
    ap.add_argument("out")
    ap.add_argument("--cols", type=int, default=8)
    ap.add_argument("--rows", type=int, default=5)
    ap.add_argument("--cell", type=int, default=144)
    ap.add_argument("--start-sheet", type=int, default=0)
    ap.add_argument("--roi", default="", help="x0,y0,x1,y1 region of the 128 crop to show (zoom on the lips)")
    a = ap.parse_args()

    root = pathlib.Path(a.root)
    paths = [p for p in pathlib.Path(a.list).read_text().splitlines() if p]
    per = a.cols * a.rows
    roi = tuple(int(v) for v in a.roi.split(",")) if a.roi else None
    cell_w = a.cell
    cell_h = a.cell if roi is None else round(a.cell * (roi[3] - roi[1]) / (roi[2] - roi[0]))
    label_h = 16
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 14)
    except OSError:
        font = ImageFont.load_default()
    out = pathlib.Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    index_lines = []
    for s in range(0, len(paths), per):
        sheet_no = a.start_sheet + s // per
        chunk = paths[s : s + per]
        sheet = Image.new("RGB", (a.cols * (cell_w + 4), a.rows * (cell_h + label_h + 4)), "white")
        draw = ImageDraw.Draw(sheet)
        for i, rel in enumerate(chunk):
            r, c = divmod(i, a.cols)
            x = c * (cell_w + 4)
            y = r * (cell_h + label_h + 4)
            img = Image.open(root / rel).convert("RGB")
            if roi:
                img = img.crop(roi)
            img = img.resize((cell_w, cell_h), Image.BICUBIC)
            sheet.paste(img, (x, y + label_h))
            draw.text((x + 2, y), str(i), fill="black", font=font)
            index_lines.append(f"{sheet_no}\t{i}\t{rel}")
        sheet.save(f"{out}-{sheet_no:03d}.png")
    pathlib.Path(f"{out}-index.tsv").write_text("\n".join(index_lines) + "\n")


if __name__ == "__main__":
    main()
