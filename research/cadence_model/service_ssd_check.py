"""End-to-end check: send UltraSuite SSD word segments through the running service.

    python -m cadence_model.service_ssd_check OUT.json [--url http://127.0.0.1:8765]
"""
import argparse
import collections
import io
import json

import numpy as np
from scipy.io import wavfile

from .smoke_test import post
from .ultrasuite import read_segment, ssd_rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--url", default="http://127.0.0.1:8765")
    a = ap.parse_args()
    results = []
    for r in ssd_rows():
        if r["label"] == "ambiguous":
            continue
        x = read_segment(r["audio"], r["start"], r["end"])
        buf = io.BytesIO(); wavfile.write(buf, 16000, (np.clip(x, -1, 1) * 32767).astype(np.int16))
        status, res = post(a.url, buf.getvalue(), {"word": r["word"], "pronunciation": r["pron"],
                                                   "targets": [{"index": r["target_index"], "phone": r["target_phone"]}],
                                                   "age": round(r["age"]) if r.get("age") else None})
        t = res["targets"][0] if status == 200 else {}
        results.append({"utt": r["utt"], "phone": r["target_phone"], "label": r["label"], "status": status,
                        "usable": res.get("quality", {}).get("usable"), "reason": res.get("quality", {}).get("reason"),
                        "matched": res.get("word_match", {}).get("matched"), "verdict": t.get("verdict"),
                        "heard": t.get("heard"), "pattern": t.get("pattern"), "confidence": t.get("confidence"),
                        "timing_ms": res.get("timing_ms")})
    summary = {}
    for name, phones in (("velar_KG", ("K", "G")), ("rhotic_R", ("R",))):
        rows = [x for x in results if x["phone"] in phones]
        err = [x for x in rows if x["label"] == "error"]
        flagged = [x for x in rows if x["verdict"] in ("substitution", "omission", "distortion")]
        tp = sum(x["label"] == "error" for x in flagged)
        decided = [x for x in rows if x["verdict"] in ("correct", "substitution", "omission", "distortion")]
        summary[name] = {
            "n": len(rows), "errors": len(err),
            "unusable": sum(not x["usable"] for x in rows), "not_matched": sum(x["usable"] and not x["matched"] for x in rows),
            "verdicts": dict(collections.Counter(x["verdict"] for x in rows)),
            "error_precision": round(tp / len(flagged), 4) if flagged else None,
            "error_recall": round(tp / len(err), 4) if err else None,
            "coverage": round(len(decided) / len(rows), 4),
            "correct_verdict_accuracy": round(np.mean([x["label"] == "correct" for x in decided if x["verdict"] == "correct"]), 4)
            if any(x["verdict"] == "correct" for x in decided) else None,
            "patterns_on_true_errors": dict(collections.Counter(x["pattern"] for x in flagged if x["label"] == "error")),
            "median_ms": float(np.median([x["timing_ms"] for x in rows if x["timing_ms"]])),
        }
    json.dump({"summary": summary, "results": results}, open(a.out, "w"), indent=1)
    print(json.dumps(summary, indent=1))


if __name__ == "__main__":
    main()
