"""Validate pilot v1 JSON, including the audio referenced by an export on disk."""
import argparse
from collections import Counter, defaultdict
from datetime import date, datetime
from hashlib import sha256
import json
import math
from pathlib import Path
import re
import wave

from .pilot_wordlist import GUARDS, position
from .phones import PHONES

CODE = r"P-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}"
ID = r"[A-Za-z0-9_-]{1,100}"


def check(condition, message):
    if not condition:
        raise ValueError(message)


def string(obj, key, pattern=None):
    value = obj[key]
    check(isinstance(value, str) and value.strip() and
          (not pattern or re.fullmatch(pattern, value)), f"invalid {key}")
    return value


def integer(obj, key, minimum, maximum=None):
    v = obj[key]
    check(type(v) is int and v >= minimum and (maximum is None or v <= maximum), f"invalid {key}")
    return v


def array(obj, key):
    result = obj[key]
    check(isinstance(result, list), f"expected array: {key}")
    return result


def unique(values, name):
    values = list(values)
    check(len(values) == len(set(values)), f"duplicate {name}")


def target(x, word_key="word", with_position=True):
    string(x, word_key)
    phones = array(x, "pronunciation")
    check(1 <= len(phones) <= 20 and all(p in PHONES and p != "DX"
                                          for p in phones), "invalid pronunciation")
    i = integer(x, "target_index", 0, len(phones)-1)
    check(x["target_phone"] == phones[i] and phones[i] in ("S", "Z"), "invalid target")
    if with_position:
        check(x["position"] == position(i, len(phones)), "incorrect position")


def words(d):
    string(d, "list_id")
    entries = array(d, "words") + array(d, "guard_words") + array(d, "anchor_words")
    for e in entries:
        target(e)
    unique((e["word"] for e in entries), "word")
    index = {e["word"]: e for e in d["words"]}
    pairs = defaultdict(dict)
    for plan in array(d, "visit_plans"):
        pair = pairs[string(plan, "plan_id")]
        visit = integer(plan, "visit", 1, 2)
        selected = array(plan, "words")
        check(visit not in pair and len(selected) == 4 and all(w in index for w in selected),
              "invalid visit plan")
        pair[visit] = selected
    check(bool(pairs), "missing plans")
    for pair in pairs.values():
        check(set(pair) == {1, 2}, "missing paired visit")
        chosen = pair[1] + pair[2]
        unique(chosen, "word within child")
        check(Counter(index[w]["target_phone"] for w in chosen) == {"S": 4, "Z": 4}
              and sorted(Counter(index[w]["position"] for w in chosen).values()) == [2, 3, 3],
              "unbalanced plan pair")


def artifact(a, key, root):
    aid = string(a, key, ID)
    if a["status"] == "skipped":
        check(a["file"] is None, "skipped attempt with file")
        return aid
    check(a.get("file") == f"audio/{aid}.wav", "invalid audio path")
    if root is not None:
        path = root / a["file"]
        check(path.resolve().is_relative_to(root.resolve()) and path.is_file(), "missing/unsafe WAV")
        with wave.open(str(path), "rb") as wav:
            check((wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) == (16000, 1, 2)
                  and wav.getcomptype() == "NONE" and 0 < wav.getnframes() <= 16000 * 120,
                  "expected 16 kHz mono PCM16 WAV")
            check(len(wav.readframes(wav.getnframes())) == 2 * wav.getnframes(), "truncated WAV")
    return aid


def export(d, root):
    code = string(d, "participant_code", CODE)
    visit = integer(d, "visit", 1, 2)
    prefix = f"{code}-v{visit}-"
    check(d["study_id"] == "cadence-sz-pilot-1" and d["stratum"] in ("natural", "enriched"), "invalid cohort")
    age = integer(d, "age_years", 6, 12)
    check(d["age_band"] == ("6-8" if age <= 8 else "9-12"), "age band mismatch")
    date.fromisoformat(d["session_date"])
    for key in ("app_build", "device_model", "wordlist_id", "visit_plan_id"):
        string(d, key)
    consent = d["consent"]
    string(consent, "parent_consent_version")
    check(type(consent["child_assent"]) is bool and consent["administered_by"] in ("SLP", "parent"), "invalid consent")
    ids, block_ids = [], []
    for group, kind, limit, count in (("blocks", "practice", 4, 4), ("anchors", "anchor", 4, 1)):
        blocks = array(d, group)
        check(len(blocks) <= limit, "too many blocks")
        for b in blocks:
            target(b)
            block_ids.append(string(b, "block_id", ID))
            check(b["kind"] == kind and b["status"] in ("refused", "complete", "incomplete"), "invalid block")
            attempts = array(b, "attempts")
            slots = 0
            for n, a in enumerate(attempts, 1):
                check(slots < count, "attempt after final slot")
                slots += a["status"] != "retry_unusable"
                check(a["attempt_id"] == f"{prefix}{b['block_id']}-a{n}", "attempt in wrong slot")
                check(integer(a, "n", 1) == n and a["status"] in ("recorded", "skipped", "retry_unusable"),
                      "invalid attempt order/status")
                if a["status"] == "skipped":
                    check(a.get("duration_s") is None, "duration on skipped attempt")
                else:
                    check(type(a["duration_s"]) in (float, int) and math.isfinite(a["duration_s"])
                          and a["duration_s"] > 0, "invalid duration")
                ids.append(artifact(a, "attempt_id", root))
            recorded = sum(a["status"] == "recorded" for a in attempts)
            check(b["status"] != "refused" or slots < count, "refusal after final slot")
            check((b["status"] == "complete") == (recorded == count), "invalid completion")
    guards = array(d, "guards")
    check(len(guards) <= 4, "too many guards")
    g1, g2 = GUARDS
    schedule = {prefix + f"G{n}": spec for n, spec in enumerate([
        ("wrong_word", g1, "moon"), ("wrong_word", g2, "bed"),
        ("quiet_room", g1, None), ("clap", g2, None)], 1)}
    for g in guards:
        check(not ({"word", "attempt_id", "block_id"} & g.keys()), "ambiguous guard fields")
        check(schedule.get(g["guard_id"]) == (g["type"], g["prompted_word"], g.get("spoken_word")),
              "unexpected guard slot or script")
        target(g, "prompted_word", False)
        check(g["status"] in ("recorded", "skipped", "retry_unusable"), "invalid guard status")
        ids.append(artifact(g, "guard_id", root))
    unique(ids, "attempt ID")
    unique(block_ids, "block ID")
    check(all(i.startswith(prefix) for i in ids), "attempt ID belongs to different visit")
    if not consent["child_assent"]:
        check(not guards and not d["anchors"] and
              all(b["status"] == "refused" and not b["attempts"] for b in d["blocks"]),
              "observations without assent")
    if root is not None:
        files = {a["file"] for _, _, a in trials(d) if a["file"]}
        inventory(root, files | {"manifest.json"}, {"audio"})


def trials(d):
    for group in ("blocks", "anchors"):
        for b in d[group]:
            for a in b["attempts"]:
                yield b["kind"], b, a
    for g in d["guards"]:
        yield "guard", g, g


def timestamp(x, key):
    check(datetime.fromisoformat(string(x, key)).tzinfo is not None, f"missing timezone for {key}")


def inventory(root, expected, directories=()):
    paths = list(root.rglob("*"))
    check(all(not p.is_symlink() and (p.is_file() or
              (p.is_dir() and p.relative_to(root).as_posix() in directories)) for p in paths),
          "unexpected directory or unsafe file")
    check({p.relative_to(root).as_posix() for p in paths if p.is_file()} == expected,
          "missing or surplus files")


PUBLIC_FIELDS = ("item_id", "word", "pronunciation", "target_index", "target_phone", "sha256")


def digest(value):
    return sha256(json.dumps(value, ensure_ascii=False, separators=(",", ":"),
                             sort_keys=True, allow_nan=False).encode()).hexdigest()


def public_digest(role, items):
    return digest([role, [[i[k] for k in PUBLIC_FIELDS] for i in items]])


def rating_file(d, root):
    items = array(d, "items")
    role = d["rater_role"]
    check(role in ("primary", "second"), "invalid rater role")
    plan_id = string(d, "plan_id", rf"{role}-[0-9]+-[0-9a-f]{{64}}-[0-9a-f]{{64}}")
    unique((string(i, "item_id", r"R[0-9]{4,}") for i in items), "item ID")
    if d["schema"] == "cadence-pilot-ratings/1.1":
        string(d, "rater_id")
        timestamp(d, "started_at")
        check(d["blinded"] is True, "ratings must be blind")
        for i in items:
            check(type(i["usable"]) is bool and i["word_said"] in ("as_prompted", "different_word", "unclear")
                  and i["confidence"] in ("sure", "unsure"), "invalid reference rating")
            eligible = i["usable"] and i["word_said"] == "as_prompted"
            check(i["verdict"] in (None, "correct", "distortion", "omission", "substitution")
                  and (i["verdict"] is not None) == eligible, "inconsistent verdict")
            check(type(i.get("play_attempted", False)) is bool, "invalid play_attempted")
            plays = integer(i, "plays", 0)
            check(not plays or i.get("play_attempted", True), "plays contradict play_attempted")
            check(plays > 0 or
                  (not i["usable"] and i.get("play_attempted") is True), "missing playback")
            timestamp(i, "rated_at")
        return
    check(plan_id.endswith("-" + public_digest(role, items)), "listening prompt digest mismatch")
    blind = d["schema"] == "cadence-pilot-listening/1"
    if blind:
        check(set(d) == {"schema", "rater_role", "plan_id", "items"}, "unexpected listening metadata")
    else:
        seed = integer(d, "seed", 0)
        private = digest([string(d, "input_sha256", r"[0-9a-f]{64}"), items])
        check(plan_id == f"{role}-{seed}-{private}-{public_digest(role, items)}", "private plan digest mismatch")
        unique((string(i, "attempt_id", ID) for i in items), "attempt ID")
    for n, i in enumerate(items, 1):
        check(i["item_id"] == f"R{n:04}", "incorrect item order")
        target(i, with_position=False)
        string(i, "sha256", r"[0-9a-f]{64}")
        if blind:
            check(set(i) == set(PUBLIC_FIELDS), "unexpected listening field")
            if root is not None:
                path = root / (i["item_id"] + ".wav")
                check(not path.is_symlink() and sha256(path.read_bytes()).hexdigest() == i["sha256"],
                      "listening audio mismatch")
        else:
            string(i, "participant_code", CODE)
            integer(i, "visit", 1, 2)
            check(type(i["sampling_prob"]) in (int, float) and 0 < i["sampling_prob"] <= 1 and
                  (role != "primary" or i["sampling_prob"] == 1), "invalid sampling probability")
    if blind and root is not None:
        inventory(root, {"listening.json"} | {i["item_id"] + ".wav" for i in items})


def validate(d, root=None):
    try:
        schema = d["schema"]
        if schema == "cadence-pilot-words/1":
            words(d)
        elif schema == "cadence-pilot-export/1":
            export(d, root)
        elif schema in ("cadence-pilot-plan/1.1", "cadence-pilot-ratings/1.1", "cadence-pilot-listening/1"):
            rating_file(d, root)
        else:
            raise ValueError("unknown schema")
    except (KeyError, TypeError, OSError, wave.Error, EOFError) as e:
        raise ValueError(f"invalid pilot file: {e}") from e
    return d


def load(path):
    path = Path(path)
    return validate(json.loads(path.read_text()), path.parent)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", nargs="+", type=Path)
    for path in parser.parse_args().paths:
        load(path)
        print(f"valid: {path}")
