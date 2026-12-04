"""Bind all planned checkpoint trajectories and research inputs before DEV."""
import json
import math
from pathlib import Path

from .data import AUDIO_HEAD, MANIFEST_PINS, SEEDS, STAGE_C, WEIGHT_SHA256, sha256
from .perturb import TRAIN_VIEW
from .ranking import RANKING
from .train import ARMS, EPOCHS


def load_run(directory, arm, seed, views, epochs=EPOCHS, objective="ctc"):
    proof_path = directory / "complete.json"
    history_path = directory / "history.json"
    proof = json.loads(proof_path.read_text())
    history = json.loads(history_path.read_text())
    selection = [row for row in history if row["phase"] == "select"]
    refit = [row for row in history if row["phase"] == "refit"]
    if (len(selection) != epochs or [row["epoch"] for row in selection] != list(range(1, epochs + 1))
            or selection + refit != history or any(not math.isfinite(row["loss"]) for row in history)):
        raise ValueError("Selection history is incomplete or not chronological")
    best = min(selection, key=lambda row: (row["edits"], row["epoch"]))
    checkpoint = directory / "refit.safetensors"
    if (proof["arm"] != arm or proof["seed"] != seed or proof["train_clips"] != 5865
            or proof.get("train_views", ["clean"]) != views or proof["selection"] != best
            or proof.get("objective", "ctc") != objective
            or [row["epoch"] for row in refit] != list(range(1, best["epoch"] + 1))
            or sha256(checkpoint) != proof["checkpoint_sha256"]):
        raise ValueError("Invalid refit lineage")
    return {"seed": seed, "file": str(checkpoint.resolve(strict=True)),
            "checkpoint_sha256": proof["checkpoint_sha256"],
            "receipt_sha256": sha256(proof_path), "history_sha256": sha256(history_path)}


def lock_runs(checkpoints, augmented, upper, ranked, train_cache, augmented_cache, protocols):
    from .upper import EPOCHS as UPPER_EPOCHS
    heads = {
        arm: [load_run(checkpoints / f"{arm}-{seed}", arm, seed, ["clean"]) for seed in SEEDS]
        for arm in ARMS
    }
    heads["augmented"] = [
        load_run(augmented / f"temporal-{seed}", "temporal", seed, ["clean", TRAIN_VIEW])
        for seed in SEEDS
    ]
    heads["upper"] = [
        load_run(upper / f"upper-{seed}", "upper", seed, ["clean"], UPPER_EPOCHS)
        for seed in SEEDS
    ]
    heads["ranked"] = [
        load_run(ranked / f"temporal-{seed}", "temporal", seed, ["clean"], objective=RANKING)
        for seed in SEEDS
    ]
    upper_config = upper / "config.json"
    settings = json.loads(upper_config.read_text())
    if (settings["train_cache_sha256"] != sha256(train_cache / "cache.json")
            or settings["epochs"] != UPPER_EPOCHS or settings["seeds"] != list(SEEDS)
            or settings["weights"] != WEIGHT_SHA256):
        raise ValueError("Upper refits do not bind the declared training cache/configuration")
    paths = [upper_config]
    for directory, view in ((train_cache, "clean"), (augmented_cache, TRAIN_VIEW)):
        path = directory / "cache.json"
        proof = json.loads(path.read_text())
        if (proof["weights"] != WEIGHT_SHA256 or proof["partition"] != "train"
                or proof.get("view", "clean") != view or len(proof["entries"]) != 5865):
            raise ValueError("Missing bound training features")
        paths.append(path)
    paths.extend(protocols)
    paths.extend(Path(__file__).parent / name for name in (
        "data.py", "features.py", "train.py", "evaluate.py", "perturb.py", "freeze.py", "upper.py", "inference.py", "incumbent.py", "ranking.py"))
    paths.extend(AUDIO_HEAD / "mdd_v1" / name for name in (
        "evaluate.py", "inventory.py", "jibo.py", "manifest.py", "prefix_decode.py", "runtime.py",
        "stage_c.py", "train_ctc.py", "xlsr_timit.py"))
    paths.extend(STAGE_C / name for name in MANIFEST_PINS)
    return {"heads": heads, "pins": {str(path.resolve(strict=True)): sha256(path) for path in paths}}


def verified_lock(path):
    info = json.loads(path.read_text())
    if not info["pins"] or any(sha256(Path(name)) != expected for name, expected in info["pins"].items()):
        raise ValueError("DEV evidence lock input/source changes")
    for arm in (*ARMS, "augmented", "upper", "ranked"):
        if [row["seed"] for row in info["heads"][arm]] != list(SEEDS):
            raise ValueError("Missing predeclared refits")
        for row in info["heads"][arm]:
            path = Path(row["file"])
            if (sha256(path) != row["checkpoint_sha256"]
                    or sha256(path.parent / "complete.json") != row["receipt_sha256"]
                    or sha256(path.parent / "history.json") != row["history_sha256"]):
                raise ValueError("Refit changed after checkpoint lock")
    return info
