"""Pack the crops the weak stage reads (train and val talkers only) into tar parts for upload.

    python -I pack_weak.py <frames.tsv> <crop-root> <out-dir> [--every 2] [--part-mb 45]

Writes <out-dir>/frames-weak.tsv (the rows used), weak.tar.part-*, and SHA256 sums.
"""

import argparse
import hashlib
import os
import pathlib
import sys
import tarfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from train import read_tsv, weak_items  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("frames")
    ap.add_argument("crop_root")
    ap.add_argument("out")
    ap.add_argument("--every", type=int, default=2)
    ap.add_argument("--part-mb", type=int, default=45)
    a = ap.parse_args()
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    frames = read_tsv(a.frames)
    keep = {i[0] for i in weak_items(frames, {"train"}, a.every, 0.2, 0.8)}
    keep |= {i[0] for i in weak_items(frames, {"val"}, 4, 0.3, 0.7)}
    head = list(frames[0].keys())
    rows = [r for r in frames if r["crop"] in keep]
    (out / "frames-weak.tsv").write_text(
        "\t".join(head) + "\n" + "\n".join("\t".join(r[h] for h in head) for r in rows) + "\n")
    tar_path = out / "weak.tar"
    with tarfile.open(tar_path, "w") as tar:
        for rel in sorted(keep):
            tar.add(pathlib.Path(a.crop_root) / rel, arcname=f"crops/{rel}")
    size = tar_path.stat().st_size
    part = a.part_mb * 1024 * 1024
    sums = []
    with open(tar_path, "rb") as f:
        k = 0
        while chunk := f.read(part):
            name = f"weak.tar.part-{k:03d}"
            (out / name).write_bytes(chunk)
            sums.append(f"{hashlib.sha256(chunk).hexdigest()}  {name}")
            k += 1
    tar_path.unlink()
    (out / "SHA256SUMS").write_text("\n".join(sums) + "\n")
    print(f"{len(keep)} crops, {size / 1e6:.0f} MB, {len(sums)} parts")


if __name__ == "__main__":
    main()
