"""Vote-event metrics and conditional paired child bootstrap for cross-fits."""
import numpy as np
from sklearn.metrics import average_precision_score

from mdd_v1.stage_d_features import FEATURE_NAMES
from multiphone_position_data import TARGETS

from .design import SETTINGS
from .features import ACOUSTIC_ARMS, ARMS, ENSEMBLE, NATIVE

REPEATS = 4000
SEED = 20261130
EPSILON = 1e-12
DISAGREEMENT = FEATURE_NAMES.index("blind_disagreement")
MEASURES = ("ap", "nll", "brier")


class TiedAP:
    def __init__(self, probability, positive):
        self.order = np.argsort(-probability, kind="stable")
        scores = probability[self.order]
        self.groups = np.r_[0, np.flatnonzero(scores[1:] != scores[:-1]) + 1]
        self.positive = positive[self.order]

    def evaluate(self, weights):
        """Count the five votes with one shared score and multiplicity per row."""
        ranked = weights[:, self.order]
        true = np.add.reduceat(ranked * self.positive, self.groups, axis=1)
        total = 5 * np.add.reduceat(ranked, self.groups, axis=1)
        tp, predicted = np.cumsum(true, axis=1), np.cumsum(total, axis=1)
        precision = np.divide(tp, predicted, out=np.zeros(tp.shape), where=predicted > 0)
        valid = (tp[:, -1] > 0) & (tp[:, -1] < predicted[:, -1])
        ap = np.full(len(weights), np.nan)
        ap[valid] = (true[valid] * precision[valid]).sum(axis=1) / tp[valid, -1]
        return ap


def losses(probability, positive):
    rate = positive / 5
    safe = np.clip(probability, EPSILON, 1 - EPSILON)
    return (-(rate * np.log(safe) + (1 - rate) * np.log1p(-safe)),
            rate * (1 - probability) ** 2 + (1 - rate) * probability ** 2)


def summarize(probability, votes, children, clips):
    positive = (votes < 2).sum(axis=1)
    if len(probability):
        value = TiedAP(probability, positive).evaluate(np.ones((1, len(probability)), dtype=np.int8))[0]
        nll, brier = losses(probability, positive)
        scores = {"ap": float(value) if np.isfinite(value) else None,
                  "nll": float(nll.mean()), "brier": float(brier.mean())}
    else:
        scores = dict.fromkeys(MEASURES)
    return {
        **scores, "positions": len(probability), "total_votes": votes.size, "below_2_votes": int(positive.sum()),
        "vote_histogram": [int((votes == rating).sum()) for rating in range(3)],
        "children": len(set(children)), "utterances": len(set(clips)),
    }


def assert_literal_vote_metrics(summary, probability, votes):
    """Independently recompute with the 49,455 literal vote events and sklearn."""
    predicted = np.repeat(probability, 5)
    events = (votes < 2).ravel()
    if not len(events):
        if any(summary[key] is not None for key in MEASURES):
            raise ValueError("Metrics exist without rows")
        return
    safe = np.clip(predicted, EPSILON, 1 - EPSILON)
    expected = {
        "ap": average_precision_score(events, predicted) if events.any() and not events.all() else None,
        "nll": -np.log(np.where(events, safe, 1 - safe)).mean(),
        "brier": np.square(events - predicted).mean(),
    }
    for key in MEASURES:
        if (summary[key] is not None if expected[key] is None
                else summary[key] is None or abs(summary[key] - expected[key]) > 1e-12):
            raise ValueError(f"Literal vote {key} disagrees with grouped metrics")


def paired(probabilities, votes, children):
    child_ids, inverse = np.unique(children, return_inverse=True)
    rng = np.random.default_rng(SEED)
    count = len(child_ids)
    # Multinomial counts are the multiplicities from drawing count whole children.
    draws = rng.multinomial(count, np.full(count, 1 / count), size=REPEATS)
    denominator = np.sum(draws * np.bincount(inverse), axis=1)
    positive = (votes < 2).sum(axis=1)
    boot = {}
    for arm, p in probabilities.items():
        ranking = TiedAP(p, positive)
        ap = np.empty(REPEATS)
        for start in range(0, REPEATS, 64):
            stop = min(start + 64, REPEATS)
            ap[start:stop] = ranking.evaluate(draws[start:stop, inverse])
        nll, brier = losses(p, positive)
        boot[arm] = {
            "ap": ap,
            "nll": np.sum(draws * np.bincount(inverse, weights=nll), axis=1) / denominator,
            "brier": np.sum(draws * np.bincount(inverse, weights=brier), axis=1) / denominator,
        }
    pairs = [
        (ENSEMBLE, NATIVE),
        *((arm, NATIVE) for arm in ACOUSTIC_ARMS[2:]),
        *((arm, control) for arm in (ENSEMBLE, NATIVE) for control in ("metadata", "metadata_espeak")),
    ]
    intervals = {}
    for left, right in pairs:
        contrast = {}
        for measure in MEASURES:
            delta = boot[left][measure] - boot[right][measure]
            finite = delta[np.isfinite(delta)]
            contrast[measure] = {
                "interval_95": np.percentile(finite, [2.5, 97.5]).tolist() if len(finite) else None,
                "valid": len(finite),
            }
        intervals[f"{left}_minus_{right}"] = contrast
    return intervals


def describe(predictions, matrices, rows, votes):
    children = np.array([row["speakerId"] for row in rows])
    clips = np.array([row["clipId"] for row in rows])
    phones = np.array([row["targetPhone"] for row in rows])
    results = {}
    for setting in SETTINGS:
        probabilities = dict(zip(ARMS, predictions[setting].T, strict=True))
        slices = {"pooled": np.ones(len(rows), dtype=bool),
                  **{phone: phones == phone for phone in TARGETS}}
        metrics = {}
        for key, keep in slices.items():
            slices_votes = votes[keep]
            metrics[key] = {}
            for arm, probability in probabilities.items():
                p = probability[keep]
                summary = summarize(p, slices_votes, children[keep], clips[keep])
                assert_literal_vote_metrics(summary, p, slices_votes)
                if arm in ACOUSTIC_ARMS:
                    summary["greedy_canonical_matches"] = int((matrices[arm][keep, DISAGREEMENT] == 0).sum())
                metrics[key][arm] = summary
        intervals = paired(probabilities, votes, children)
        for pair, measures in intervals.items():
            left, right = pair.split("_minus_")
            for measure in MEASURES:
                measures[measure]["delta"] = metrics["pooled"][left][measure] - metrics["pooled"][right][measure]
        results[setting] = {"pooled": metrics.pop("pooled"), "by_phone": metrics, "paired": intervals}
    primary = results["crossed"]["paired"][f"{ENSEMBLE}_minus_{NATIVE}"]
    ap, nll = primary["ap"], primary["nll"]
    ap_pass = (ap["delta"] >= .02 and ap["interval_95"][0] > 0)
    nll_pass = (nll["delta"] <= -.01 and nll["interval_95"][1] < 0)
    return {
        "bootstrap": {"draws": REPEATS, "seed": SEED, "unit": "whole child",
                      "fixed_cross_fitted_models": True},
        "primary_screen": {"pass": ap_pass and nll_pass, "ap_pass": ap_pass, "nll_pass": nll_pass,
                           "ap_minimum_gain": .02, "nll_minimum_reduction": .01},
        "settings": results,
    }
