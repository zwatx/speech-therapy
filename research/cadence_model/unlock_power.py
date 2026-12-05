"""Sample sizes for the phase-3 unlock protocol (phase3/UNLOCK-PROTOCOL.md).

    python -m cadence_model.unlock_power --tpr 0.30 --fpr 0.003 [--pi 0.10] [--bound 0.85]

Prevalence-adjusted precision at operating prevalence pi:
    PPV = pi*TPR / (pi*TPR + (1-pi)*FPR),  logit PPV = logit(pi) + log TPR - log FPR.
Lower 95% bound from the delta method on log TPR and log FPR, each inflated by a child design effect
DE = 1 + (m - 1) * ICC (m attempts per child). Power = P(lower bound >= bound) when the planning
values are true. The protocol's actual test is a child-cluster bootstrap; this is for planning.
"""
import argparse
import math


def lower_bound(tpr, fpr, n_err, n_ok, pi, de_err, de_ok, z=1.96):
    lg = math.log(pi / (1 - pi)) + math.log(tpr) - math.log(fpr)
    se = math.sqrt(de_err * (1 - tpr) / (n_err * tpr) + de_ok * (1 - fpr) / (n_ok * fpr))
    return lg, se


def power(tpr, fpr, n_err, n_ok, pi=0.10, bound=0.85, de_err=2.0, de_ok=2.0):
    lg, se = lower_bound(tpr, fpr, n_err, n_ok, pi, de_err, de_ok)
    target = math.log(bound / (1 - bound))
    # P(estimate - 1.96 se >= target) with estimate ~ N(lg, se)
    zval = (lg - 1.96 * se - target) / se
    return 0.5 * (1 + math.erf(zval / math.sqrt(2)))


def required(tpr, fpr, pi=0.10, bound=0.85, want=0.8, ratio=10, de_err=2.0, de_ok=2.0):
    """Smallest n_err (with n_ok = ratio * n_err) giving the wanted power; None if unreachable."""
    ppv = pi * tpr / (pi * tpr + (1 - pi) * fpr)
    if ppv <= bound:
        return None, round(ppv, 4)
    for n_err in range(20, 200001, 10):
        if power(tpr, fpr, n_err, ratio * n_err, pi, bound, de_err, de_ok) >= want:
            return n_err, round(ppv, 4)
    return None, round(ppv, 4)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tpr", type=float, required=True)
    ap.add_argument("--fpr", type=float, required=True)
    ap.add_argument("--pi", type=float, default=0.10)
    ap.add_argument("--bound", type=float, default=0.85)
    ap.add_argument("--ratio", type=float, default=10)
    a = ap.parse_args()
    n, ppv = required(a.tpr, a.fpr, a.pi, a.bound, ratio=a.ratio)
    print({"planning_ppv": ppv, "n_error_attempts": n, "n_correct_attempts": None if n is None else int(a.ratio * n)})


if __name__ == "__main__":
    main()
