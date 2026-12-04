"""Evaluate frozen heads on the previously used JIBO DEV split."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path

import numpy as np
import torch

from mdd_v1.evaluate import align
from mdd_v1.inventory import PHONES
from .data import STAGE_C, check_disjoint, load_split, sha256, write_json
from .freeze import lock_runs, verified_lock
from .perturb import DEV_VIEWS
from .ranking import CONSONANTS
from .train import ARMS, cache_rows, distance, load_weights, predict

INCUMBENT = "stage-c-greedy"
ENRICHED = "temporal-ensemble"


def load_ensemble(arm, references, device):
    if arm == "upper":
        from .upper import load_weights as load_upper
        return [load_upper(Path(row["file"]), device) for row in references]
    architecture = "temporal" if arm in ("augmented", "ranked") else arm
    return [load_weights(architecture, Path(row["file"]), device) for row in references]


def run_inference(clips, cache, frozen, lock_info, device, view, incumbent_receipt):
    frozen_heads = lock_info["heads"]
    manifest = json.loads((cache / "cache.json").read_text())
    if manifest["lock_sha256"] != sha256(frozen):
        raise ValueError("DEV features were not made after this checkpoint lock")
    frames = cache_rows(cache, "dev", clips, view)
    predictions = {"xlsr-native-greedy": {
        clip.id: manifest["entries"][clip.id]["native_greedy"] for clip in clips
    }}
    if view == "clean":
        from .incumbent import STAGE_C_PREDICTIONS, STAGE_C_SHA256
        replay = json.loads(incumbent_receipt.read_text())
        if (replay["exact_predictions"] != len(clips) or replay["lock_sha256"] != sha256(frozen)
                or replay["checkpoint_sha256"] != STAGE_C_SHA256
                or replay["predictions_sha256"] != sha256(STAGE_C_PREDICTIONS)):
            raise ValueError("Incumbent predictions are not bound to their verified checkpoint")
        predictions[INCUMBENT] = json.loads(STAGE_C_PREDICTIONS.read_text())
    arms = (*ARMS, "augmented", "upper", "ranked") if view == "clean" else ("temporal", "augmented")
    for arm in arms:
        references = frozen_heads[arm]
        models = load_ensemble(arm, references, device)
        ensemble, individuals = predict(models, clips, frames, device)
        predictions[f"{arm}-ensemble"] = ensemble
        for reference, prediction in zip(references, individuals, strict=True):
            predictions[f"{arm}-{reference['seed']}"] = prediction
    return predictions


def count_edits(reference, hypothesis):
    counts = Counter(reference=len(reference), substitutions=0, deletions=0, insertions=0,
                     consonant_reference=sum(phone in CONSONANTS for phone in reference),
                     consonant_substitutions=0, consonant_deletions=0, consonant_insertions=0)
    phones = {phone: Counter(reference=0, substitutions=0, deletions=0, insertions=0)
              for phone in PHONES}
    displacements = Counter()
    for ref_index, hyp_index in align(reference, hypothesis):
        if ref_index is None:
            predicted = hypothesis[hyp_index]
            counts["insertions"] += 1
            counts["consonant_insertions"] += predicted in CONSONANTS
            if predicted in phones:
                phones[predicted]["insertions"] += 1
            displacements[f"(insert) {predicted}"] += 1
            continue
        actual = reference[ref_index]
        phones[actual]["reference"] += 1
        if hyp_index is None:
            counts["deletions"] += 1
            counts["consonant_deletions"] += actual in CONSONANTS
            phones[actual]["deletions"] += 1
            displacements[f"(delete) {actual}"] += 1
        elif actual != hypothesis[hyp_index]:
            counts["substitutions"] += 1
            counts["consonant_substitutions"] += actual in CONSONANTS
            phones[actual]["substitutions"] += 1
            displacements[f"{actual} → {hypothesis[hyp_index]}"] += 1
    counts["edits"] = counts["substitutions"] + counts["deletions"] + counts["insertions"]
    if counts["edits"] != distance(reference, hypothesis):
        raise ValueError("Alignment counts disagree with independent edit distance")
    return counts, phones, displacements


def rates(counts):
    return dict(counts, phone_error_rate=(counts["edits"] / counts["reference"]
                                         if counts["reference"] else None),
                consonant_sub_delete_rate=(
                    (counts["consonant_substitutions"] + counts["consonant_deletions"])
                    / counts["consonant_reference"] if counts["consonant_reference"] else None))


def score_predictions(train, dev, hypotheses):
    observed = {clip.phones for clip in train}
    totals = Counter()
    slices = defaultdict(Counter)
    children = defaultdict(Counter)
    by_phone = defaultdict(Counter)
    confusions = Counter()
    per_clip = {}
    if hypotheses.keys() != {clip.id for clip in dev}:
        raise ValueError("Unexpected hypothesis split membership")
    for clip in dev:
        hypothesis = hypotheses[clip.id]
        if not isinstance(hypothesis, list) or set(hypothesis) - {*PHONES, "<unk>"}:
            raise ValueError("Unexpected predicted phones")
        counts, phone_counts, clip_confusions = count_edits(clip.phones, hypothesis)
        per_clip[clip.id] = counts["edits"]
        totals.update(counts)
        children[clip.child].update(counts)
        duration = "up_to_2s" if clip.samples <= 32000 else "over_2s"
        sequence = "seen" if clip.phones in observed else "unseen"
        for key in (f"task:{clip.task}", f"duration:{duration}", f"production:{sequence}",
                    f"task_duration:{clip.task}/{duration}"):
            slices[key].update(counts)
            slices[key]["clips"] += 1
        for phone, values in phone_counts.items():
            by_phone[phone].update(values)
        confusions.update(clip_confusions)
    return {"overall": rates(totals), "slices": {key: rates(row) for key, row in slices.items()},
            "phones": {key: dict(row) for key, row in by_phone.items()},
            "top_confusions": confusions.most_common(20)}, children, per_clip


def bootstrap(incumbent, challenger):
    children = sorted(incumbent)
    if challenger.keys() != incumbent.keys():
        raise ValueError("Paired child sets differ")
    n = np.array([incumbent[child]["reference"] for child in children])
    consonants = np.array([incumbent[child]["consonant_reference"] for child in children])
    for index, child in enumerate(children):
        if challenger[child]["reference"] != n[index] or challenger[child]["consonant_reference"] != consonants[index]:
            raise ValueError("Paired denominator changed")
    delta = np.array([challenger[child]["edits"] - incumbent[child]["edits"] for child in children])
    consonant_errors = lambda row: row["consonant_substitutions"] + row["consonant_deletions"]
    consonant_delta = np.array([consonant_errors(challenger[child]) - consonant_errors(incumbent[child])
                               for child in children])
    deletion_delta = np.array([challenger[child]["consonant_deletions"] - incumbent[child]["consonant_deletions"]
                               for child in children])
    samples = np.random.default_rng(390423).integers(0, len(children), (4000, len(children)))
    return {"phones_delta": float(delta.sum() / n.sum()),
            "phones_95": np.quantile(delta[samples].sum(1) / n[samples].sum(1), [.025, .975]).tolist(),
            "consonants_delta": float(consonant_delta.sum() / consonants.sum()),
            "consonants_95": np.quantile(
                consonant_delta[samples].sum(1) / consonants[samples].sum(1), [.025, .975]).tolist(),
            "consonant_deletions_delta": float(deletion_delta.sum() / consonants.sum()),
            "consonant_deletions_95": np.quantile(
                deletion_delta[samples].sum(1) / consonants[samples].sum(1), [.025, .975]).tolist(),
            "child_wins": int((delta < 0).sum()), "child_losses": int((delta > 0).sum()),
            "child_ties": int((delta == 0).sum())}


def report(train, dev, predictions, view):
    scores, children, utterances = {}, {}, {}
    for name, hypotheses in predictions.items():
        scores[name], children[name], utterances[name] = score_predictions(train, dev, hypotheses)
    paired = {}
    baseline = INCUMBENT if view == "clean" else ENRICHED
    for name in sorted(predictions.keys() - {baseline}):
        result = bootstrap(children[baseline], children[name])
        differences = np.array([utterances[name][clip.id] - utterances[baseline][clip.id]
                                for clip in dev])
        result.update(utterance_wins=int((differences < 0).sum()),
                      utterance_losses=int((differences > 0).sum()), utterance_ties=int((differences == 0).sum()))
        paired[name] = result
    comparison = {"view": view, "utterances": len(dev), "children": len(children[baseline]),
                  "reference_phones": scores[baseline]["overall"]["reference"], "scores": scores,
                  "paired_baseline": baseline, "paired": paired,
                  "paired_augmentation_vs_temporal": bootstrap(
                      children[ENRICHED], children["augmented-ensemble"])}
    if view == "clean":
        observed = scores[INCUMBENT]["overall"]["phone_error_rate"]
        expected = json.loads((STAGE_C / "result.json").read_text())["best_dev_PER"]
        if abs(observed - expected) > 1e-12:
            raise ValueError("Stage C DEV comparison did not reproduce its reported PER")
        ranked = bootstrap(children[ENRICHED], children["ranked-ensemble"])
        comparison["paired_ranked_vs_temporal"] = ranked
        comparison["ranked_deletion_screen"] = (ranked["consonant_deletions_delta"] <= -.02
                                                and ranked["phones_delta"] < 0
                                                and ranked["consonant_deletions_95"][1] < 0)
        primary = paired[ENRICHED]
        comparison.update(primary=ENRICHED, substantial_development_gain=(
            primary["phones_delta"] <= -.05 and primary["phones_95"][1] < 0
            and primary["consonants_delta"] < 0))
    return comparison


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    lock = commands.add_parser("lock")
    lock.add_argument("checkpoints", type=Path)
    lock.add_argument("augmented_checkpoints", type=Path)
    lock.add_argument("upper_checkpoints", type=Path)
    lock.add_argument("ranked_checkpoints", type=Path)
    lock.add_argument("train_cache", type=Path)
    lock.add_argument("augmented_cache", type=Path)
    lock.add_argument("protocols", type=Path, nargs=4)
    lock.add_argument("output", type=Path)
    run = commands.add_parser("evaluate")
    run.add_argument("frozen", type=Path)
    run.add_argument("cache", type=Path)
    run.add_argument("output", type=Path)
    run.add_argument("--incumbent-receipt", type=Path)
    run.add_argument("--device", choices=("cpu", "mps"), default="cpu")
    recount = commands.add_parser("recount")
    recount.add_argument("frozen", type=Path)
    recount.add_argument("evaluation", type=Path)
    recount.add_argument("output", type=Path)
    for command in (run, recount):
        command.add_argument("--view", choices=("clean", *DEV_VIEWS), default="clean")
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError("Output already exists")
    if args.command == "lock":
        write_json(args.output, lock_runs(args.checkpoints, args.augmented_checkpoints,
                                          args.upper_checkpoints, args.ranked_checkpoints, args.train_cache, args.augmented_cache, args.protocols))
        return
    lock_info = verified_lock(args.frozen)
    if args.command == "recount":
        predictions_path = args.evaluation / "predictions.json"
        receipt = json.loads((args.evaluation / "receipt.json").read_text())
        if (receipt["view"] != args.view or receipt["frozen_sha256"] != sha256(args.frozen)
                or receipt["predictions_sha256"] != sha256(predictions_path)):
            raise ValueError("Recount requires intact predictions from the declared acoustic view")
    elif args.view == "clean" and args.incumbent_receipt is None:
        raise ValueError("Clean evaluation requires a frozen incumbent replay receipt")
    train = load_split("train")
    dev = load_split("dev")
    check_disjoint(train, dev)
    if args.command == "recount":
        predictions = json.loads(predictions_path.read_text())
        write_json(args.output, report(train, dev, predictions, args.view))
        return
    args.output.mkdir(parents=True, exist_ok=False)
    torch.set_num_threads(6 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    predictions = run_inference(dev, args.cache, args.frozen, lock_info, args.device, args.view, args.incumbent_receipt)
    write_json(args.output / "predictions.json", predictions)
    write_json(args.output / "metrics.json", report(train, dev, predictions, args.view))
    write_json(args.output / "receipt.json", {
        "view": args.view,
        "frozen_sha256": sha256(args.frozen), "features_sha256": sha256(args.cache / "cache.json"),
        "predictions_sha256": sha256(args.output / "predictions.json"),
        "metrics_sha256": sha256(args.output / "metrics.json"),
        "incumbent_replay_receipt_sha256": sha256(args.incumbent_receipt) if args.view == "clean" else None,
        "incumbent_predictions_sha256": sha256(STAGE_C / "dev-predictions.json") if args.view == "clean" else None,
        "device": args.device,
    })


if __name__ == "__main__":
    main()
