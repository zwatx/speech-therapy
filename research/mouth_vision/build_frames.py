"""Join per-frame crop metadata with the publisher's phone alignments.

Run with `python -I` (reads downloaded, untrusted alignment JSON).

    python -I build_frames.py <derived-dir> <alignment-dir> <split.json> <out.tsv>

Each output row is one video frame: crop path, talker, split, time, visibility, geometry, the
aligned phone at that time, its relative position inside the phone, and a coarse viseme class
used as a weak training target. Weak classes come only from the forced alignment of what the
talker was asked to say; they are not visual ground truth.
"""

import json
import pathlib
import sys

VISEME = {
    "bilabial": {"p", "b", "m"},
    "labiodental": {"f", "v"},
    "dental": {"th", "dh"},
    "rounded": {"uw", "ow", "w", "uh"},
    "spread": {"iy", "ih", "ey", "s", "z"},
    "open": {"aa", "ae", "ay", "aw", "ah", "ao"},
    "lateral": {"l"},
}
VISEME_CLASSES = ["sil", "bilabial", "labiodental", "dental", "rounded", "spread", "open", "lateral", "other"]
GEOMETRY = ["lipSpread", "aperture", "innerWidth", "innerArea", "outerHeight", "roundingProxy", "chinDrop", "interocularPixels", "roll"]


def viseme(phone: str) -> str:
    base = phone.split("_")[0].lower()
    if base.startswith("sil") or base in {"sp", ""}:
        return "sil"
    for name, members in VISEME.items():
        if base in members:
            return name
    return "other"


def main() -> None:
    derived, align_dir, split_path, out_path = map(pathlib.Path, sys.argv[1:5])
    split = json.loads(split_path.read_text())
    side = {t: k for k in ("train", "val", "test") for t in split[k]}
    header = ["crop", "talker", "split", "video", "cond", "frame", "t", "visibility", "luminance", "phone", "phone_pos", "phone_dur", "viseme"] + GEOMETRY
    rows = ["\t".join(header)]
    missing_align = 0
    phones_seen: dict[str, int] = {}
    for meta in sorted((derived / "frames").glob("*/*.jsonl")):
        video = meta.stem
        talker = video.split("_")[0]
        cond = video.split("_")[1]
        align_file = align_dir / f"{video}.json"
        segments = []
        if align_file.exists():
            data = json.loads(align_file.read_text())
            segments = data.get(video, [])
        else:
            missing_align += 1
        for line in meta.read_text().splitlines():
            if not line.strip():
                continue
            r = json.loads(line)
            if "crop" not in r:
                continue
            t = float(r["t"])
            phone, pos, dur = "", -1.0, 0.0
            for seg in segments:
                start = float(seg["offset"])
                d = float(seg["duration"])
                if start <= t < start + d:
                    phone, pos, dur = seg["phone"], (t - start) / d if d > 0 else 0.5, d
                    break
            if phone:
                phones_seen[phone.split("_")[0].lower()] = phones_seen.get(phone.split("_")[0].lower(), 0) + 1
            g = r.get("geometry", {})
            rows.append("\t".join(str(x) for x in [
                r["crop"], talker, side.get(talker, "none"), video, cond, r["frame"], f"{t:.4f}",
                r["visibility"], f"{r.get('luminance', -1):.4f}", phone or "NA", f"{pos:.3f}", f"{dur:.3f}",
                viseme(phone) if phone else "NA",
            ] + [f"{g[k]:.5f}" if g.get(k) is not None else "NA" for k in GEOMETRY]))
    out_path.write_text("\n".join(rows) + "\n")
    print(f"rows {len(rows) - 1}, videos without alignment {missing_align}")
    print("phones:", dict(sorted(phones_seen.items(), key=lambda kv: -kv[1])))


if __name__ == "__main__":
    main()
