"""Build fully verified primary and block-sampled second-SLP listening plans."""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import random
from tempfile import TemporaryDirectory

from .pilot_schema import PUBLIC_FIELDS, check, digest, load, public_digest, string, trials, validate
from .pilot_wordlist import PILOT

SEED = 20261204
REHEARSAL = {"app_build": "synthetic", "parent_consent_version": "pc-1"}


def config_options(parser):
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--rehearsal", action="store_true", help="use the fixed synthetic configuration")
    group.add_argument("--config", type=Path, help="lead-approved build and consent version JSON")


def configuration(args):
    config = REHEARSAL if args.rehearsal else json.loads(args.config.read_text())
    for key in REHEARSAL:
        string(config, key)
    return config


def pair_for(code, pairs):
    """Match the kit’s unsigned 64-bit FNV-1a assignment."""
    value = 0xcbf29ce484222325
    for byte in code.encode():
        value = ((value ^ byte) * 0x100000001b3) & 0xffffffffffffffff
    return pairs[value % len(pairs)]


def visits(folder, config):
    seen, metadata, attempts = set(), {}, set()
    wordlist = PILOT / "wordlist.json"
    expected = next(line.split()[0] for line in (PILOT / "FROZEN-SHA256.txt").read_text().splitlines()
                    if line.split()[1] == "../pilot/wordlist.json")
    check(sha256(wordlist.read_bytes()).hexdigest() == expected, "word list freeze mismatch")
    wl = load(wordlist)
    plans = {(p["plan_id"], p["visit"]): p["words"] for p in wl["visit_plans"]}
    vocabulary = {e["word"]: e for group in ("words", "anchor_words", "guard_words") for e in wl[group]}
    pairs = sorted({pair for pair, _ in plans})
    for path in sorted(Path(folder).rglob("manifest.json")):
        d = load(path)
        c, v = d["participant_code"], d["visit"]
        key = c, v
        check(key not in seen, "duplicate child visit")
        seen.add(key)
        info = d["stratum"], d["visit_plan_id"]
        check(metadata.setdefault(c, info) == info, "stratum or plan pair changed")
        planned = plans.get((d["visit_plan_id"], v))
        check(d["wordlist_id"] == wl["list_id"] and planned is not None, "wrong word list or plan")
        check(d["app_build"] == config["app_build"] and
              d["consent"]["parent_consent_version"] == config["parent_consent_version"], "unapproved build or consent")
        check(d["visit_plan_id"] == pair_for(c, pairs), "wrong assigned plan pair")
        anchors = [e["word"] for e in wl["anchor_words"][(v-1)*4:v*4]]
        for blocks, prefix, assigned in ((d["blocks"], "B", planned), (d["anchors"], "A", anchors)):
            slots = {f"{prefix}{n}": w for n, w in enumerate(assigned, 1)}
            check(all(slots.get(b["block_id"]) == b["word"] for b in blocks), "unexpected word in slot")
        for b in d["blocks"] + d["anchors"] + d["guards"]:
            entry = vocabulary[b.get("word") or b["prompted_word"]]
            check(all(b[k] == entry[k] for k in ("target_phone", "target_index", "pronunciation")),
                  "word differs from frozen vocabulary")
        for _, _, a in trials(d):
            aid = a.get("attempt_id") or a["guard_id"]
            check(aid not in attempts, "reused recording ID")
            attempts.add(aid)
        yield path.parent, d
    check(bool(seen), "no visit manifests found")


def collect(data):
    groups = {}
    for folder, d in sorted(data, key=lambda pair: (pair[1]["participant_code"], pair[1]["visit"])):
        for kind, b, a in trials(d):
            if not a.get("file"):
                continue
            c, v = d["participant_code"], d["visit"]
            key = c, v, b.get("block_id") or b["guard_id"]
            category = kind, d["stratum"], b["target_phone"]
            if key not in groups:
                groups[key] = category, []
            groups[key][1].append(dict(participant_code=c, visit=v, attempt_id=a.get("attempt_id") or a["guard_id"],
                                       word=b.get("word") or b["prompted_word"], target_phone=b["target_phone"],
                                       target_index=b["target_index"], pronunciation=b["pronunciation"],
                                       sha256=sha256((folder / a["file"]).read_bytes()).hexdigest()))
    return groups


def bind(plan, ratings):
    check(plan["schema"] == "cadence-pilot-plan/1.1" and ratings["schema"] == "cadence-pilot-ratings/1.1",
          "expected private plan and ratings")
    check(plan["plan_id"] == ratings["plan_id"] and plan["rater_role"] == ratings["rater_role"],
          "ratings do not match plan")
    validate(plan)
    validate(ratings)
    expected = {i["item_id"]: i["attempt_id"] for i in plan["items"]}
    check(set(expected) == {i["item_id"] for i in ratings["items"]}, "incomplete or mismatched ratings")
    for i in ratings["items"]:
        check(i.get("attempt_id", expected[i["item_id"]]) == expected[i["item_id"]], "mismatched attempt")
    return {expected[i["item_id"]]: i for i in ratings["items"]}


def reference(r):
    if r["usable"] and r["word_said"] == "as_prompted" and r["verdict"] is not None:
        return int(r["verdict"] != "correct")
    return None


def sample(groups, primary, rng):
    cells = defaultdict(list)
    for key, ((kind, stratum, phone), items) in groups.items():
        if kind == "practice":
            ratings = [primary[i["attempt_id"]] for i in items]
            difficult = any(reference(r) != 0 or r["confidence"] == "unsure" for r in ratings)
            cells[stratum, phone, difficult].append(key)
    # Equal allocation, redistributing exhausted cells; SRS without replacement within cell.
    n = min(150, sum(map(len, cells.values())))
    sizes = defaultdict(int)
    for _ in range(n):
        s = min((s for s in cells if sizes[s] < len(cells[s])), key=lambda s: (sizes[s], s))
        sizes[s] += 1
    return {key: sizes[s] / len(keys) for s, keys in cells.items() for key in rng.sample(keys, sizes[s])}


def build(data, seed=SEED, primary=None):
    rng = random.Random(seed)
    data = list(data)
    groups = collect(data)
    probs = {k: 1.0 for k in groups} if primary is None else sample(groups, primary, rng)
    queues = {k: groups[k][1][:] for k in probs}
    for q in queues.values():
        rng.shuffle(q)
    items, previous = [], None
    # Reserve a slot for a dominant block if deferring it would force adjacency.
    while queues:
        total = sum(map(len, queues.values()))
        options = [k for k in queues if k != previous] or list(queues)
        forced = [k for k in options if len(queues[k])*2 > total]
        k = rng.choice(forced or options)
        item = queues[k].pop()
        items.append(dict(item, item_id=f"R{len(items)+1:04}", sampling_prob=probs[k]))
        previous = k
        if not queues[k]:
            del queues[k]
    role = "primary" if primary is None else "second"
    manifests = sorted((d for _, d in data), key=lambda d: (d["participant_code"], d["visit"]))
    input_sha256 = digest(manifests)
    private = digest([input_sha256, items])
    plan_id = f"{role}-{seed}-{private}-{public_digest(role, items)}"
    return validate(dict(schema="cadence-pilot-plan/1.1", plan_id=plan_id, input_sha256=input_sha256,
                         rater_role=role, seed=seed, items=items))


def write_package(data, plan, output):
    """Stage a verified blind directory, keeping the lead's private join outside it."""
    dest = output.parent / ("listening-" + plan["plan_id"])
    check(not dest.exists() and not output.exists(), "plan or listening directory already exists")
    roots = {(d["participant_code"], d["visit"]): folder for folder, d in data}
    public = dict(schema="cadence-pilot-listening/1", plan_id=plan["plan_id"], rater_role=plan["rater_role"],
                  items=[{k: i[k] for k in PUBLIC_FIELDS} for i in plan["items"]])
    with TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "listening"
        stage.mkdir()
        for i in plan["items"]:
            src = roots[i["participant_code"], i["visit"]] / "audio" / (i["attempt_id"] + ".wav")
            (stage / (i["item_id"] + ".wav")).write_bytes(src.read_bytes())
        manifest = stage / "listening.json"
        manifest.write_text(json.dumps(public, indent=2))
        load(manifest)
        with output.open("x") as out:
            json.dump(plan, out, indent=2)
        try:
            stage.rename(dest)
        except OSError:
            output.unlink()
            raise
    return dest


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("exports", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--primary-ratings", type=Path, help="build second-SLP plan after primary rating")
    config_options(p)
    a = p.parse_args()
    data = list(visits(a.exports, configuration(a)))
    plan = build(data)
    if a.primary_ratings:
        plan = build(data, primary=bind(plan, load(a.primary_ratings)))
    print(write_package(data, plan, a.output))
