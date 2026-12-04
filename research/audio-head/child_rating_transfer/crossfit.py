"""Run and replay fixed HGB cross-fits from slot features and five observed ratings."""
import argparse
import json
from pathlib import Path
import sys
import time

import joblib
import numpy as np
import sklearn
from sklearn.ensemble import HistGradientBoostingClassifier
from threadpoolctl import threadpool_limits

from child_ctc_transfer.data import sha256, write_json

from .data import load_cohort, roster_binding
from .design import SETTINGS, WORD_SEED, make_design, memberships, support
from .features import ARMS, bind, load_matrices, verify_bindings
from .metrics import describe

HGB = {
    "max_iter": 200, "learning_rate": .08, "max_leaf_nodes": 15, "min_samples_leaf": 50,
    "l2_regularization": 1., "random_state": 43, "early_stopping": False,
}
THREADS = 6


def vote_training_rows(indices, votes):
    counts = np.column_stack(((votes == 2).sum(axis=1), (votes < 2).sum(axis=1)))
    fractions = counts[indices] / 5
    positive = fractions[:, 1] > 0
    negative = fractions[:, 0] > 0
    rows = np.r_[indices[positive], indices[negative]]
    labels = np.repeat([1, 0], [positive.sum(), negative.sum()])
    weights = np.r_[fractions[positive, 1], fractions[negative, 0]]
    if not positive.any() or not negative.any() or abs(weights.sum() - len(indices)) > 1e-10:
        raise ValueError("Invalid class or vote-fraction support in fit rows")
    return rows, labels, weights


def check_binding(path, expected):
    if bind(path) != expected:
        raise ValueError(f"Bound path or SHA-256 differs: {path}")


def model_name(cell, arm):
    return f"{cell.key}-{arm}.joblib"


def plan(matrix_path, clips, rows, cells, votes):
    source = Path(__file__).resolve().parent
    return {
        "partition": "SpeechOcean official TRAIN ages 6–12",
        "roster_sha256": roster_binding(clips, rows),
        "features": bind(matrix_path / "complete.json"),
        "arms": list(ARMS), "settings": list(SETTINGS), "word_seed": WORD_SEED, "hgb": HGB,
        "versions": {"python": sys.version, "numpy": np.__version__, "sklearn": sklearn.__version__,
                     "joblib": joblib.__version__},
        "sources": [bind(source / name) for name in ("crossfit.py", "design.py", "metrics.py")],
        "cells": memberships(cells),
        "support": {cell.key: support(cell, rows, votes) for cell in cells},
    }


def fit(matrix_path, run):
    clips, rows = load_cohort()
    matrices = load_matrices(matrix_path, clips, rows)
    cells, _, _, votes = make_design(clips, rows)
    run.mkdir(mode=0o700, exist_ok=False)
    models = run / "models"
    models.mkdir()
    design = run / "plan.json"
    write_json(design, plan(matrix_path, clips, rows, cells, votes))

    files = {}
    start = time.monotonic()
    for cell in cells:
        ix, labels, weights = vote_training_rows(cell.fit, votes)
        for arm, matrix in matrices.items():
            model = HistGradientBoostingClassifier(**HGB).fit(matrix[ix], labels, sample_weight=weights)
            if model.n_iter_ != HGB["max_iter"] or model.classes_.tolist() != [0, 1]:
                raise ValueError("Incomplete or misdirected HGB fit")
            name = model_name(cell, arm)
            joblib.dump(model, models / name)
            files[name] = sha256(models / name)
        print(f"Fit {cell.key}: {len(cell.fit)} fit rows, {len(cell.held)} held rows, "
              f"{time.monotonic() - start:.1f}s", flush=True)
    write_json(run / "fitted.json", {
        "plan": bind(design), "models": files, "fits": len(files), "seconds": time.monotonic() - start,
    })


def replay_models(run, cells, matrices, row_count):
    fitted = json.loads((run / "fitted.json").read_text())
    check_binding(run / "plan.json", fitted["plan"])
    expected = {model_name(cell, arm) for cell in cells for arm in ARMS}
    if fitted["models"].keys() != expected or fitted["fits"] != len(expected):
        raise ValueError("Missing or extra saved HGB fit")
    predictions = {setting: np.full((row_count, len(ARMS)), np.nan) for setting in SETTINGS}
    for cell in cells:
        values = predictions[cell.setting]
        if not np.isnan(values[cell.held]).all():
            raise ValueError("Held occurrence scored twice")
        for j, arm in enumerate(ARMS):
            name = model_name(cell, arm)
            path = run / "models" / name
            if sha256(path) != fitted["models"][name]:
                raise ValueError("Saved HGB changed")
            model = joblib.load(path)
            if (not isinstance(model, HistGradientBoostingClassifier)
                    or any(model.get_params()[k] != v for k, v in HGB.items())
                    or model.classes_.tolist() != [0, 1] or model.n_iter_ != HGB["max_iter"]):
                raise ValueError("Saved HGB recipe or output class differs")
            values[cell.held, j] = model.predict_proba(matrices[arm][cell.held])[:, 1]
    if any(not np.isfinite(p).all() or (p < 0).any() or (p > 1).any() for p in predictions.values()):
        raise ValueError("Invalid or missing cross-fit predictions")
    return predictions


def archive_payload(predictions, rows, folds, groups, votes):
    return {
        **predictions, "arms": np.array(ARMS), "child_fold": folds, "word_group": groups, "votes": votes,
        **{key: np.array([row[key] for row in rows]) for key in (
            "id", "clipId", "speakerId", "age", "targetPhone", "targetWord", "wordIndex", "phoneIndex",
            "canonicalIndex", "sourceIndex",
        )},
    }


def score_or_verify(matrix_path, run, result, verify):
    clips, rows = load_cohort()
    matrices = load_matrices(matrix_path, clips, rows)
    cells, folds, groups, votes = make_design(clips, rows)
    saved_plan = json.loads((run / "plan.json").read_text())
    if saved_plan != plan(matrix_path, clips, rows, cells, votes):
        raise ValueError("Frozen cross-fit design differs")
    predictions = replay_models(run, cells, matrices, len(rows))
    payload = archive_payload(predictions, rows, folds, groups, votes)
    if not verify:
        result.mkdir(mode=0o700, exist_ok=False)
        np.savez_compressed(result / "predictions.npz", **payload)
    else:
        complete = json.loads((result / "complete.json").read_text())
        for name in ("fitted", "metrics", "predictions"):
            path = run / "fitted.json" if name == "fitted" else result / Path(complete[name]["path"]).name
            check_binding(path, complete[name])
        feature_info = json.loads((matrix_path / "inputs.json").read_text())
        refit_inputs = []
        for refit in feature_info["jibo_refits"]:
            checkpoint = Path(refit["file"])
            refit_inputs += [
                {"path": str(checkpoint), "sha256": refit["checkpoint_sha256"]},
                {"path": str(checkpoint.parent / "complete.json"), "sha256": refit["receipt_sha256"]},
                {"path": str(checkpoint.parent / "history.json"), "sha256": refit["history_sha256"]},
            ]
        verify_bindings([feature_info["frame_cache"], *feature_info["sources"], *feature_info["data"],
                         *feature_info["espeak"].values(), *refit_inputs])
        with np.load(result / "predictions.npz", allow_pickle=False) as archive:
            if set(archive.files) != payload.keys() or any(
                not np.array_equal(archive[key], value) for key, value in payload.items()
            ):
                raise ValueError("Saved model predictions or row identities did not replay exactly")
    metrics = describe(predictions, matrices, rows, votes)
    if verify:
        if json.loads((result / "metrics.json").read_text()) != metrics:
            raise ValueError("Saved metrics or paired intervals did not replay exactly")
        print(f"Verified {len(cells) * len(ARMS)} saved models, {len(rows)} exact prediction rows "
              f"per setting, literal-vote metrics, and paired intervals.", flush=True)
    else:
        write_json(result / "metrics.json", metrics)
        write_json(result / "complete.json", {
            "metrics": bind(result / "metrics.json"), "predictions": bind(result / "predictions.npz"),
            "fitted": bind(run / "fitted.json"),
        })
        print(json.dumps(metrics["primary_screen"]), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("fit", "score", "verify"))
    parser.add_argument("features", type=Path)
    parser.add_argument("run", type=Path)
    parser.add_argument("result", type=Path, nargs="?")
    args = parser.parse_args()
    if (args.action == "fit") != (args.result is None):
        parser.error("Supply result directory for score and verify only")
    with threadpool_limits(limits=THREADS):
        if args.action == "fit":
            fit(args.features, args.run)
        else:
            score_or_verify(args.features, args.run, args.result, args.action == "verify")


if __name__ == "__main__":
    main()
