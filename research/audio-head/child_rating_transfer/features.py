"""Build matched, label-free Stage D feature rows from the projected CTC heads."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import time

import numpy as np
import torch
from torch.nn import functional as F

from child_ctc_transfer.data import MODEL, SEEDS, WEIGHT_SHA256, sha256, write_json
from child_ctc_transfer.freeze import load_run
from child_ctc_transfer.train import VOCAB, load_weights, source_head
from mdd_v1.stage_d_features import FEATURE_NAMES, NUMERIC_NAMES, extract
from multiphone_local_features import SCALAR_NAMES
from speechocean_audit import FILES as METADATA_PINS

from .cache import read_cache
from .data import METADATA, OUTPUT, PINS, POSITION_DATA, REPO, WORK, checked_bytes, load_cohort, roster_binding

NATIVE = "projected_native"
ENSEMBLE = "temporal_ensemble"
REPLICATES = tuple(f"temporal_{seed}" for seed in SEEDS)
ACOUSTIC_ARMS = (NATIVE, ENSEMBLE, *REPLICATES)
ARMS = (*ACOUSTIC_ARMS, "metadata", "metadata_espeak")
POSITION_NAMES = ("utterance_position", "word_phone_position", "word_position", "word_metadata_present")
METADATA_COLUMNS = [FEATURE_NAMES.index(name) for name in POSITION_NAMES] + list(
    range(len(NUMERIC_NAMES), len(FEATURE_NAMES))
)
ARM_COLUMNS = {
    **{arm: FEATURE_NAMES for arm in ACOUSTIC_ARMS},
    "metadata": [FEATURE_NAMES[i] for i in METADATA_COLUMNS],
    "metadata_espeak": [FEATURE_NAMES[i] for i in METADATA_COLUMNS] + SCALAR_NAMES,
}
SCALAR_DIR = POSITION_DATA.parent / "position-scalars-v1"
SCALAR_REPORT_SHA = "5b2828cec062b50c575334c8f4182e1d7a712c869bf6ae90867417a9eb5698b9"
SCALAR_PLAN_SHA = "d404c3762dc2bb70105dde70b8cc030b6ebda8e4ee74c06d908a251d27643cca"


def bind(path):
    return {"path": str(path.resolve(strict=True)), "sha256": sha256(path)}


def load_espeak(clips, rows):
    report_path = SCALAR_DIR / "report.json"
    plan_path = SCALAR_DIR / "plan.json"
    matrix_path = SCALAR_DIR / "scalars.npy"
    report = json.loads(checked_bytes(report_path, SCALAR_REPORT_SHA))
    plan = json.loads(checked_bytes(plan_path, SCALAR_PLAN_SHA))
    matrix_info = report["matrix"]
    cohort_sha = PINS[POSITION_DATA / "cohort.json"]
    if (report["authorPartition"] != "train" or report["authorTestInferencePerformed"] is not False
            or report["complete"] is not True or report["labelsUsedForExtraction"] is not False
            or report["plan"]["sha256"] != SCALAR_PLAN_SHA
            or report["inputs"]["cohort"]["sha256"] != cohort_sha
            or plan["inputs"]["cohort"]["sha256"] != cohort_sha
            or matrix_info["columns"] != plan["scalarNames"] or matrix_info["columns"] != SCALAR_NAMES
            or matrix_info["dtype"] != "float32" or matrix_info["shape"] != [28227, 13]
            or report["positions"] != 28227 or len(set(report["rowIds"])) != 28227):
        raise ValueError("Frozen eSpeak export has unexpected schema or lineage")
    by_clip = {entry["id"]: entry for entry in plan["clips"]}
    ordered = {}
    for clip in clips:
        entry = by_clip[clip.id]
        if (entry["speakerId"] != clip.child or entry["age"] != clip.age
                or entry["audioSha256"] != clip.digest or entry["sampleCount"] != clip.samples
                or tuple(w["text"].upper() for w in entry["words"]) != clip.words):
            raise ValueError("eSpeak clip identity differs")
        for record in entry["rows"]:
            if record["id"] in ordered:
                raise ValueError("Duplicate eSpeak occurrence")
            ordered[record["id"]] = record
    if ordered.keys() != {row["id"] for row in rows}:
        raise ValueError("eSpeak child row coverage differs")
    indices = []
    for row in rows:
        scalar = ordered[row["id"]]
        if (scalar["rowIndex"] != row["sourceIndex"]
                or report["rowIds"][scalar["rowIndex"]] != row["id"]
                or any(scalar[k] != row[k] for k in (
                    "clipId", "canonicalIndex", "wordIndex", "phoneIndex", "targetId", "targetPhone"
                ))):
            raise ValueError("eSpeak occurrence and ordered matrix identity differ")
        indices.append(scalar["rowIndex"])
    if dict(Counter(row["targetPhone"] for row in rows)) != report["support"]["child6to12"]:
        raise ValueError("eSpeak child phone support differs")
    matrix_binding = bind(matrix_path)
    if matrix_binding["sha256"] != matrix_info["sha256"]:
        raise ValueError("eSpeak scalar matrix changed")
    matrix = np.load(matrix_path, allow_pickle=False)
    if matrix.dtype != np.float32 or list(matrix.shape) != matrix_info["shape"] or not np.isfinite(matrix).all():
        raise ValueError("Unexpected eSpeak scalar matrix")
    return matrix[indices], {
        "report": {"path": str(report_path), "sha256": SCALAR_REPORT_SHA},
        "plan": {"path": str(plan_path), "sha256": SCALAR_PLAN_SHA},
        "matrix": matrix_binding,
    }


@torch.inference_mode()
def posteriors(frames, weights, models):
    values = torch.from_numpy(frames).unsqueeze(0).float()
    lengths = torch.tensor([frames.shape[1]], dtype=torch.long)
    native = F.linear(values[0, -1], *weights).log_softmax(dim=-1)
    temporal = torch.stack([model(values, lengths)[0].log_softmax(dim=-1) for model in models])
    # Log of the equal probability mixture, not softmax of average logits.
    ensemble = temporal.exp().mean(dim=0).log()
    return dict(zip(ACOUSTIC_ARMS, (native, ensemble, *temporal), strict=True))


def source_bindings(snapshot):
    here = Path(__file__).resolve().parent
    audio_head = here.parent
    paths = [OUTPUT / "PROTOCOL.md", WORK / "JIBO-PROTOCOL.md",
             *(here / f"{name}.py" for name in ("cache", "data", "features")),
             *(audio_head / name for name in (
                 "mdd_v1/stage_d_features.py", "mdd_v1/gop.py", "mdd_v1/evaluate.py",
                 "mdd_v1/inventory.py", "mdd_v1/runtime.py", "mdd_v1/xlsr_timit.py",
                 "child_ctc_transfer/data.py", "child_ctc_transfer/features.py",
                 "child_ctc_transfer/train.py", "child_ctc_transfer/freeze.py",
                 "multiphone_position_data.py", "speechocean_audit.py", "speechocean_r_label_audit.py",
             )),
             *(MODEL / name for name in (
                 "config.json", "vocab.json", "added_tokens.json", "tokenizer_config.json",
                 "preprocessor_config.json",
             ))]
    bindings = []
    for path in paths:
        copy = snapshot / path.relative_to(REPO)
        copy.parent.mkdir(parents=True, exist_ok=True)
        with copy.open("xb") as stream:
            stream.write(path.read_bytes())
        bindings.append({**bind(copy), "original_path": str(path)})
    return bindings


def verify_bindings(bindings):
    for info in bindings:
        if sha256(Path(info["path"])) != info["sha256"]:
            raise ValueError(f"Bound input has changed: {info['path']}")


def source_inputs():
    return [
        *({"path": str(path), "sha256": digest} for path, digest in PINS.items()),
        *({"path": str(METADATA / name), "sha256": METADATA_PINS[name][1]} for name in (
            "train/utt2spk", "train/spk2age", "resource/scores.json", "resource/scores-detail.json",
        )),
        {"path": str(MODEL / "model.safetensors"), "sha256": WEIGHT_SHA256},
    ]


def build(cache, head_root, destination):
    clips, rows = load_cohort()
    inputs = source_inputs()
    verify_bindings(inputs)

    refits = [load_run(head_root / f"temporal-{seed}", "temporal", seed, ["clean"]) for seed in SEEDS]
    models = [load_weights("temporal", Path(info["file"]), "cpu") for info in refits]
    weights = source_head()
    torch.set_num_threads(6)
    torch.set_num_interop_threads(1)
    destination.mkdir(mode=0o700, exist_ok=False)

    source = source_bindings(destination / "source-snapshot")
    espeak, espeak_inputs = load_espeak(clips, rows)
    write_json(destination / "inputs.json", {
        "roster_sha256": roster_binding(clips, rows), "torch_version": str(torch.__version__),
        "frame_cache": bind(cache / "cache.json"), "jibo_refits": refits,
        "espeak": espeak_inputs, "sources": source, "data": inputs, "columns": ARM_COLUMNS,
    })

    slots = defaultdict(list)
    for index, row in enumerate(rows):
        slots[row["clipId"]].append((index, row["canonicalIndex"], row["targetPhone"]))
    matrices = {arm: np.full((len(rows), len(FEATURE_NAMES)), np.nan, dtype=np.float32)
                for arm in ACOUSTIC_ARMS}
    clipped = Counter({arm: 0 for arm in ACOUSTIC_ARMS})
    start = time.monotonic()
    for number, (clip, frames) in enumerate(read_cache(cache, clips, rows), 1):
        row_ids, canonical_ids, phones = zip(*slots[clip.id], strict=True)
        record = {"id": clip.id, "speaker": clip.child, "canonical": clip.phones,
                  "source": "speechocean762", "scores": ()}
        for arm, log_probs in posteriors(frames, weights, models).items():
            if log_probs.shape != (clip.frames, VOCAB) or not torch.isfinite(log_probs).all():
                raise ValueError("Invalid frame posterior")
            matrix, occurrences, count = extract(record, log_probs, clip.word_phones)
            if any(occurrences[slot]["index"] != slot or occurrences[slot]["phone"] != phone
                   for slot, phone in zip(canonical_ids, phones, strict=True)):
                raise ValueError("CTC feature occurrence identity differs")
            matrices[arm][list(row_ids)] = matrix[list(canonical_ids)]
            clipped[arm] += count
        if number % 20 == 0 or number == 1 or number == len(clips):
            print(f"CTC features {number}/{len(clips)} clips, {time.monotonic() - start:.1f}s", flush=True)

    metadata = matrices[NATIVE][:, METADATA_COLUMNS]
    if not all(np.array_equal(metadata, matrix[:, METADATA_COLUMNS]) for matrix in matrices.values()):
        raise ValueError("Canonical metadata differs across acoustic arms")
    matrices["metadata"] = metadata
    matrices["metadata_espeak"] = np.column_stack((metadata, espeak))
    for arm, matrix in matrices.items():
        if matrix.shape != (len(rows), len(ARM_COLUMNS[arm])) or not np.isfinite(matrix).all():
            raise ValueError(f"Incomplete feature matrix: {arm}")
    data_path = destination / "features.npz"
    np.savez_compressed(data_path, row_id=np.array([row["id"] for row in rows]), **matrices)
    write_json(destination / "complete.json", {
        "inputs": bind(destination / "inputs.json"), "matrices": bind(data_path),
        "seconds": time.monotonic() - start, "clipped_replacement_or_deletion_ratios": dict(clipped),
    })


def load_matrices(directory, clips, rows):
    proof = json.loads((directory / "complete.json").read_text())
    if (proof["inputs"] != bind(directory / "inputs.json")
            or proof["matrices"] != bind(directory / "features.npz")):
        raise ValueError("Feature matrix or provenance input binding differs")
    inputs = json.loads((directory / "inputs.json").read_text())
    if inputs["roster_sha256"] != roster_binding(clips, rows) or inputs["columns"] != ARM_COLUMNS:
        raise ValueError("Feature population or column schema differs")
    with np.load(directory / "features.npz", allow_pickle=False) as archive:
        if (set(archive.files) != {"row_id", *ARMS}
                or not np.array_equal(archive["row_id"], [row["id"] for row in rows])):
            raise ValueError("Feature matrix row order differs")
        matrices = {arm: archive[arm] for arm in ARMS}
    if any(matrix.dtype != np.float32 or matrix.shape != (len(rows), len(ARM_COLUMNS[arm]))
           or not np.isfinite(matrix).all() for arm, matrix in matrices.items()):
        raise ValueError("Invalid saved feature matrices")
    return matrices


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path)
    parser.add_argument("heads", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    build(args.cache, args.heads, args.destination)


if __name__ == "__main__":
    main()
