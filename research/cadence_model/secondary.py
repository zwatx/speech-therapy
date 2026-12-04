"""UltraSuite SLT secondary scores (rating of the expected substitution) for SSD items."""
import csv
import math
from pathlib import Path

LABELS = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/data/ultrasuite/labels-uxtd-uxssd-upx"


def secondary_means():
    """(corpus, utt, word, PHONE) -> mean secondary score. Missing secondary = 1 when primary > 3
    (Ribeiro et al. 2021: the secondary rating is requested only when primary <= 3)."""
    acc = {}
    for corpus, path in (("ultrasuite-uxssd", "uxssd/pronunciation_scores/uxssd-pronunciation-scores.csv"),
                         ("ultrasuite-upx", "upx/pronunciation_scores/upx-pronunciation-scores.csv")):
        with (LABELS / path).open() as f:
            for row in csv.DictReader(f):
                sec = row["secondary_score"]
                try:
                    sec = float(sec)
                except ValueError:
                    sec = float("nan")
                if math.isnan(sec):
                    if int(row["primary_score"]) > 3:
                        sec = 1.0
                    else:
                        continue
                key = (corpus, row["utt"], row["word"].lower(), row["phone"].upper())
                acc.setdefault(key, []).append(sec)
    return {k: sum(v) / len(v) for k, v in acc.items()}
