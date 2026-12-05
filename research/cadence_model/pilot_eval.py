"""Offline S/Z feasibility report. All outputs contain coded research data."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path

import numpy as np
from scipy.stats import beta

from .analyzer import Analyzer
from .pilot_plan import SEED, bind, build, config_options, configuration, reference, visits
from .pilot_schema import check, load, trials
from .pilot_wordlist import PILOT


def frozen():
    base = PILOT.parent / "model"
    for line in (PILOT / "FROZEN-SHA256.txt").read_text().splitlines():
        expected, name = line.split()
        with (base / name).open("rb") as f:
            check(hashlib.file_digest(f, "sha256").hexdigest() == expected, f"freeze mismatch: {name}")
    return Analyzer(base / "bundle-v4-candidate")


def score(data, analyzer, ratings, plan):
    hashes = {i["attempt_id"]: i["sha256"] for i in plan["items"]}
    rows = {}
    for folder, d in data:
        for kind, b, a in trials(d):
            if not a.get("file"):
                continue
            aid = a.get("attempt_id") or a["guard_id"]
            audio = (folder / a["file"]).read_bytes()
            check(hashlib.sha256(audio).hexdigest() == hashes[aid], "source audio changed before scoring")
            result = analyzer.analyze(audio,
                                      dict(word=b.get("word") or b["prompted_word"], pronunciation=b["pronunciation"],
                                           targets=[dict(index=b["target_index"], phone=b["target_phone"])],
                                           age=d["age_years"]))
            t = result["targets"][0]
            evidence = t.get("session_evidence")
            error = t["verdict"] in ("substitution", "omission", "distortion")
            if evidence or error:
                check(result["quality"]["usable"] and result["word_match"]["matched"], "model gate violation")
            rows[aid] = dict(kind=kind, participant_code=d["participant_code"], visit=d["visit"],
                             status=a["status"], quality=result["quality"], word_match=result["word_match"],
                             session_evidence=evidence, model_verdict=t["verdict"], rating=ratings[aid])
    return rows


def counts(data, rows, secondary, weights):
    by_child, strata, blocks = defaultdict(Counter), {}, []
    for _, d in data:
        code, stratum = d["participant_code"], d["stratum"]
        c = by_child[code]
        strata[code] = stratum
        c["visits"] += 1
        c["absent_blocks"] += 4 - len(d["blocks"])
        for kind, b, a in trials(d):
            c[f"{kind}_{a['status']}"] += 1
            if not a.get("file"):
                continue
            aid = a.get("attempt_id") or a["guard_id"]
            row = rows[aid]
            first = reference(row["rating"])
            c[f"{kind}_model_unusable"] += not row["quality"]["usable"]
            c[f"{kind}_reference_unscorable"] += first is None
            if kind == "guard":
                g = "wrong_word" if b["type"] == "wrong_word" else "nonspeech"
                confirmed = (row["rating"]["word_said"] == "different_word" if g == "wrong_word"
                             else not row["rating"]["usable"])
                adverse = row["session_evidence"] is True or row["model_verdict"] in ("substitution","omission","distortion")
                c[g] += 1
                c[g+"_adverse"] += adverse
                c[g+"_confirmed"] += confirmed
                c[g+"_confirmed_adverse"] += confirmed and adverse
            if aid in secondary and first is not None:
                other = reference(secondary[aid])
                if other is not None:
                    c[f"pair{first}{other}"] += 1 / weights[aid]
                    c["pairs_raw"] += 1
        for b in d["blocks"]:
            c[b["status"]] += 1
            take = [rows[a["attempt_id"]] for a in b["attempts"] if a["status"] == "recorded"]
            refs = [reference(r["rating"]) for r in take]
            c["evaluable_tries"] += sum(x is not None for x in refs)
            c["correct"] += refs.count(0)
            full = b["status"] == "complete"
            truth = refs.count(1) >= 2 if full and None not in refs else None
            flag = sum(r["session_evidence"] is True for r in take) >= 3 if full else None
            blocks.append(dict(child=code, visit=d["visit"], block=b["block_id"], word=b["word"],
                               status=b["status"], flag=flag, erring=truth))
            if truth is not None:
                c["evaluable"] += 1
                c["erring"] += truth
                c["hit"] += truth and flag
                c["false_flags"] += not truth and flag
                c["nonerring"] += not truth
    for code, c in by_child.items():
        c["missing_visits"] = 2 - c["visits"]
        c["absent_blocks"] += 4 * c["missing_visits"]
        c["child"] = 1
        c["observed_negative_child"] = int(c["nonerring"] > 0)
        c["any_false_flag"] = int(c["false_flags"] > 0)
        c["eligible_harm"] = int(strata[code] == "natural" and c["evaluable"] == 8 and c["correct"] >= .9 * 32)
        c["harmed"] = c["eligible_harm"] * int(c["false_flags"] > 0)
    return by_child, strata, blocks


def metrics(children, strata, draws=10000):
    keys = sorted(set().union(*(v.keys() for v in children.values()), {"pair00","pair01","pair10","pair11",
        "any_false_flag","observed_negative_child","complete","erring","evaluable","hit","false_flags","nonerring","child","visits","eligible_harm","harmed"}))
    rng = np.random.default_rng(SEED)
    totals = {}
    for s in ("natural", "enriched"):
        group = [v for c,v in children.items() if strata[c] == s]
        n = len(group)
        matrix = np.array([[v[k] for k in keys] for v in group]).reshape(n, len(keys))
        weights = rng.multinomial(n, [1/n]*n, size=draws) if n else np.zeros((draws, 0))
        totals[s] = np.vstack((matrix.sum(axis=0), weights @ matrix))
    totals["all"] = totals["natural"] + totals["enriched"]
    result = {}

    def interval(name, a):
        finite = a[1:][np.isfinite(a[1:])]
        result[name] = dict(value=float(a[0]) if np.isfinite(a[0]) else None,
                            ci95=np.percentile(finite,[2.5,97.5]).tolist() if len(finite) and np.isfinite(a[0]) else None,
                            defined_resamples=len(finite))

    with np.errstate(divide="ignore", invalid="ignore"):
        for s, mat in totals.items():
            col = dict(zip(keys, mat.T))
            interval(s+"_affected_child_fraction", col["any_false_flag"]/col["observed_negative_child"])
            interval(s+"_completion", col["complete"] / (8*col["child"]))
            interval(s+"_visits_per_child", col["visits"]/col["child"])
            interval(s+"_gated_recall", col["hit"]/col["erring"])
            interval(s+"_false_flag_rate", col["false_flags"]/col["nonerring"])
            if s == "natural":
                interval("natural_prevalence", col["erring"]/col["evaluable"])
                interval("natural_child_harm", col["harmed"]/col["eligible_harm"])
            if s == "all":
                a,b,c,d = [col["pair"+k] for k in ("00","01","10","11")]
                n = a+b+c+d
                observed = (a+d)/n
                chance = ((a+b)*(a+c)+(c+d)*(b+d))/n**2
                interval("kappa", (observed-chance)/(1-chance))
                interval("agreement", observed)
    den = sum(v["eligible_harm"] for v in children.values())
    num = sum(v["harmed"] for v in children.values())
    result["natural_child_harm"].update(denominator=den, numerator=num,
        exact_upper95=None if not den else 1.0 if den == num else float(beta.ppf(.95, num+1, den-num)))
    return result


def burden(ledger, children, strata):
    # Aggregate approach counts include families who declined. No identity mapping here.
    if ledger is None:
        return {"status": "screening log unavailable"}
    by_s = {}
    with Path(ledger).open() as f:
        for r in csv.DictReader(f):
            s = r["stratum"]
            check(s in ("natural","enriched") and s not in by_s, "invalid screening stratum")
            approached, eligible, enrolled = [int(r[k]) for k in ("approached","eligible","enrolled")]
            exported = sum(x == s for x in strata.values())
            check(0 <= exported <= enrolled <= eligible <= approached, "screening counts inconsistent")
            # Independent households; invert the exact binomial enrollment-yield limits.
            lo = beta.ppf(.025, enrolled, approached-enrolled+1) if enrolled else 0
            hi = beta.ppf(.975, enrolled+1, approached-enrolled) if approached > enrolled else 1
            completed = [v["complete"] for k, v in children.items() if strata[k] == s] + [0]*(enrolled-exported)
            completion_ci = None
            if enrolled:
                rng = np.random.default_rng(SEED)
                draws = rng.choice(completed, (10000, enrolled)).mean(axis=1)/8
                completion_ci = np.percentile(draws, [2.5, 97.5]).tolist()
            by_s[s] = dict(completion_all_enrolled_ci95=completion_ci, approached_per_enrolled_ci95=([1/hi, 1/lo if lo else None] if approached else None),
                           approached=approached, eligible=eligible, enrolled=enrolled, exported=exported,
                           no_export=enrolled-exported, approached_per_enrolled=approached/enrolled if enrolled else None,
                           completion_all_enrolled=sum(v["complete"] for k,v in children.items() if strata[k] == s)
                           /(8*enrolled) if enrolled else None)
    check(set(by_s) == {"natural","enriched"}, "missing screening stratum")
    return by_s


def run(exports, primary_path, second_path, output, config, ledger=None):
    data = list(visits(exports, config))
    primary_file, second_file = load(primary_path), load(second_path)
    check(primary_file["rater_id"] != second_file["rater_id"], "two independent raters required")
    plan = build(data)
    primary = bind(plan, primary_file)
    second_plan = build(data, primary=primary)
    second = bind(second_plan, second_file)
    weights = {i["attempt_id"]: i["sampling_prob"] for i in second_plan["items"]}
    rows = score(data, frozen(), primary, plan)
    children, strata, blocks = counts(data, rows, second, weights)
    for aid, rating in second.items():
        rows[aid].update(secondary_rating=rating, sampling_prob=weights[aid])
    sampled = sum(any(a["attempt_id"] in second for a in b["attempts"]) for _,d in data for b in d["blocks"])
    report = dict(study="Silent S/Z feasibility only", double_rated_blocks=sampled,
                  reliability_sample_target_met=sampled >= 150,
                  estimates=metrics(children, strata), enrollment_burden=burden(ledger, children, strata),
                  totals_by_stratum={s:dict(sum((v for k,v in children.items() if strata[k] == s), Counter()))
                                     for s in ("natural","enriched")},
                  max_false_flags=max(v["false_flags"] for v in children.values()),
                  per_child={k:dict(v, stratum=strata[k]) for k,v in children.items()},
                  blocks=blocks, attempts=rows)
    with Path(output).open("x") as f:
        json.dump(report, f, indent=2, allow_nan=False)
    return report


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for key in ("exports", "primary", "secondary", "report"):
        p.add_argument(key, type=Path)
    p.add_argument("--ledger", type=Path)
    config_options(p)
    a = p.parse_args()
    run(a.exports, a.primary, a.secondary, a.report, configuration(a), a.ledger)
