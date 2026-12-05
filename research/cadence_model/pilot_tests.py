"""Synthetic contract, sampling and estimator checks, including real offline inference."""
import copy
import json
from pathlib import Path
import random
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

import numpy as np
from scipy.io import wavfile

from . import pilot_eval as ev
from .pilot_plan import REHEARSAL, bind, build, sample, visits, write_package, pair_for
from .pilot_schema import PUBLIC_FIELDS, load, trials, validate
from .pilot_wordlist import generate, PILOT


def manifest(visit=1):
    wl = generate()
    word = next(e for e in wl["words"] if e["word"] == wl["visit_plans"][visit + 1]["words"][0])
    attempts = []
    for n in range(1, 6):
        aid = f"P-7F3K-v{visit}-B1-a{n}"
        attempts.append(dict(attempt_id=aid, n=n, file=f"audio/{aid}.wav", duration_s=.6,
                             status="retry_unusable" if n == 1 else "recorded"))
    return dict(schema="cadence-pilot-export/1", study_id="cadence-sz-pilot-1",
                participant_code="P-7F3K", visit=visit, stratum="natural", age_years=8, age_band="6-8",
                session_date="2026-12-04", app_build="synthetic", device_model="synthetic",
                wordlist_id=wl["list_id"], visit_plan_id="B",
                consent=dict(parent_consent_version="pc-1", child_assent=True, administered_by="SLP"),
                blocks=[dict(word, kind="practice", block_id="B1", status="complete", attempts=attempts)],
                anchors=[], guards=[])


def ratings(plan):
    items = []
    for item in plan["items"]:
        items.append(dict(item_id=item["item_id"], usable=True,
                          word_said="as_prompted", verdict="correct", confidence="sure",
                          notes="", rated_at="2026-12-04T00:01:00Z", plays=1))
    return validate(dict(schema="cadence-pilot-ratings/1.1", plan_id=plan["plan_id"], items=items,
                         rater_role=plan["rater_role"], rater_id=plan["rater_role"],
                         started_at="2026-12-04T00:00:00Z", blinded=True))


class PilotTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def fixture(self, m):
        folder = self.folder / "exports" / f"visit{m['visit']}"
        (folder / "audio").mkdir(parents=True, exist_ok=True)
        (folder / "manifest.json").write_text(json.dumps(m))
        t = np.arange(9600) / 16000
        for n, (_, _, a) in enumerate(trials(m)):
            if a["file"]:
                wavfile.write(folder / a["file"], 16000, (4000 * np.sin(2*np.pi*(220+n)*t)).astype("int16"))
        return folder, m

    def test_words(self):
        self.assertEqual(validate(generate()), load(PILOT/"wordlist.json"))
        bad = generate()
        bad["visit_plans"][0]["words"][0] = bad["visit_plans"][1]["words"][0]
        with self.assertRaises(ValueError):
            validate(bad)

    def test_manifest(self):
        for field, value in (("file","../secret"), ("status","skipped"), ("n",2)):
            d = manifest()
            d["blocks"][0]["attempts"][0][field] = value
            with self.assertRaises(ValueError):
                validate(d)
        d = manifest()
        d["consent"]["child_assent"] = False
        with self.assertRaises(ValueError):
            validate(d)

    def test_plans(self):
        data = [self.fixture(manifest())]
        p = build(data)
        self.assertEqual(p, build(data))
        r = ratings(p)
        invalid = copy.deepcopy(r)
        invalid["items"].pop()
        with self.assertRaises(ValueError):
            bind(p, invalid)
        r["items"][0]["usable"] = False
        with self.assertRaises(ValueError):
            validate(r)
        p["items"][0]["sampling_prob"] = .5
        with self.assertRaises(ValueError):
            validate(p)

    def test_stratification(self):
        groups, refs = {}, {}
        for n in range(200):
            aid = str(n)
            groups[aid] = (("practice","natural","S"), [dict(attempt_id=aid)])
            refs[aid] = dict(usable=True, word_said="as_prompted", verdict="correct",
                             confidence="unsure" if n < 20 else "sure")
        selected = sample(groups, refs, random.Random(123))
        self.assertEqual(len(selected), 150)
        self.assertEqual(sum(p == 1 for p in selected.values()), 20)
        self.assertEqual(set(selected.values()), {1,130/180})

    def test_counts(self):
        m = manifest()
        p = build([self.fixture(m)])
        refs = bind(p, ratings(p))
        rows = {k:dict(rating=v, session_evidence=k[-1] in "123", quality=dict(usable=True)) for k,v in refs.items()}
        def decision():
            return ev.counts([(None,m)], rows, {}, {})[2][0]
        self.assertFalse(decision()["flag"])  # retry does not count
        rows[next(k for k in rows if k.endswith("4"))]["session_evidence"] = True
        self.assertTrue(decision()["flag"])
        rows[next(k for k in rows if k.endswith("3"))]["rating"]["verdict"] = "distortion"
        self.assertFalse(decision()["erring"])  # mixed negative
        rows[next(k for k in rows if k.endswith("2"))]["rating"]["verdict"] = "omission"
        self.assertTrue(decision()["erring"])
        rows[next(k for k in rows if k.endswith("5"))]["rating"]["word_said"] = "different_word"
        self.assertIsNone(decision()["erring"])

    def test_exact_harm_bound(self):
        from collections import Counter
        c = {i: Counter(eligible_harm=1,child=1) for i in range(60)}
        r = ev.metrics(c,dict.fromkeys(c,"natural"), draws=50)
        self.assertAlmostEqual(r["natural_child_harm"]["exact_upper95"], .04870291, places=6)
        self.assertIsNone(r["kappa"]["value"])

    def test_partial_visits_and_guards(self):
        d = manifest()
        guard = dict(generate()["guard_words"][0])
        guard.update(type="wrong_word", prompted_word=guard.pop("word"), spoken_word="moon",
                     guard_id="P-7F3K-v1-G1", status="recorded", file="audio/P-7F3K-v1-G1.wav")
        d["guards"].append(guard)
        d["blocks"][0].update(status="refused", attempts=[])
        data = [self.fixture(validate(d))]
        p = build(data)
        self.assertEqual(len(p["items"]), 1)
        rows = {"P-7F3K-v1-G1":dict(quality=dict(usable=True), word_match=dict(matched=True),
                    model_verdict="unsure", session_evidence=True,
                    rating=dict(usable=True, word_said="different_word", verdict=None))}
        children, strata, blocks = ev.counts(data, rows, {}, {})
        c = children["P-7F3K"]
        self.assertEqual((c["wrong_word_confirmed_adverse"],c["refused"],c["absent_blocks"]), (1,1,7))
        self.assertIsNone(blocks[0]["flag"])
        with TemporaryDirectory() as tmp:
            ledger = Path(tmp)/"screening.csv"
            ledger.write_text("stratum,approached,eligible,enrolled\nnatural,4,3,2\nenriched,0,0,0\n")
            stats = ev.burden(ledger, children, strata)
            self.assertEqual(stats["natural"]["no_export"], 1)
            self.assertEqual(stats["natural"]["approached_per_enrolled"], 2)
            self.assertIsNone(stats["enriched"]["approached_per_enrolled"])

    def test_kappa(self):
        from collections import Counter
        c = {1: Counter(child=1,pair00=10,pair11=10,pair10=5,pair01=5)}
        result = ev.metrics(c, {1:"natural"}, draws=40)
        self.assertAlmostEqual(result["kappa"]["value"], 1/3)
        self.assertAlmostEqual(result["agreement"]["ci95"][0], 2/3)

    def test_bound_audio_inventory_and_package(self):
        root, m = self.fixture(manifest())
        data = list(visits(root.parent, REHEARSAL))
        p = build(data)
        first = ratings(p)
        dest = write_package(data, p, self.folder / "private.json")
        blind = load(dest / "listening.json")
        self.assertTrue(all(set(i) == set(PUBLIC_FIELDS) for i in blind["items"]))
        self.assertEqual({i["item_id"] for i in blind["items"]}, {i["item_id"] for i in first["items"]})
        for field, value in [("word", "other"), ("target_index", 0), ("sha256", "0"*64)]:
            bad = copy.deepcopy(blind)
            bad["items"][0][field] = value
            with self.assertRaises(ValueError):
                validate(bad)
        clip = dest / "R0001.wav"
        clip.write_bytes(b"wrong")
        with self.assertRaises(ValueError):
            load(dest / "listening.json")
        clip.unlink()
        with self.assertRaises(ValueError):
            load(dest / "listening.json")
        named = [root / a["file"] for _, _, a in trials(m)]
        named[0].write_bytes(named[1].read_bytes())
        with self.assertRaisesRegex(ValueError, "match plan"):
            bind(build(list(visits(root.parent, REHEARSAL))), first)
        with self.assertRaisesRegex(ValueError, "changed before scoring"):
            ev.score(data, None, bind(p, first), p)
        (root / "unlisted.wav").write_bytes(named[0].read_bytes())
        with self.assertRaisesRegex(ValueError, "surplus"):
            list(visits(root.parent, REHEARSAL))
        m["consent"]["child_assent"] = False
        m["blocks"] = []
        (root / "manifest.json").write_text(json.dumps(m))
        with self.assertRaisesRegex(ValueError, "surplus"):
            load(root / "manifest.json")

    def test_preflight_configuration_and_assent_refusal(self):
        m = manifest()
        m["consent"]["child_assent"] = False
        m["blocks"][0].update(status="refused", attempts=[])
        m["app_build"] = "rehearsed-custom-build"
        root, _ = self.fixture(m)
        config = self.folder / "freeze.json"
        config.write_text(json.dumps(dict(REHEARSAL, app_build=m["app_build"])))
        out = self.folder / "private.json"
        args = [sys.executable, "-m", "cadence_model.pilot_plan", str(root.parent), str(out)]
        self.assertNotEqual(subprocess.run(args, capture_output=True).returncode, 0)
        subprocess.run(args + ["--config", str(config)], capture_output=True, check=True)
        self.assertEqual(load(out)["items"], [])
        self.assertNotEqual(subprocess.run(args + ["--rehearsal"], capture_output=True).returncode, 0)

    def test_explicit_skip_and_guard_mix(self):
        m = manifest()
        b = m["blocks"][0]
        b.update(status="incomplete", attempts=[dict(n=1, attempt_id="P-7F3K-v1-B1-a1",
                                                     status="skipped", file=None)])
        validate(m)
        del b["attempts"][0]["file"]
        with self.assertRaises(ValueError):
            validate(m)
        b["attempts"] = []
        e = dict(generate()["guard_words"][0])
        e["prompted_word"] = e.pop("word")
        m["guards"] = [dict(e, guard_id=f"P-7F3K-v1-G{n}", type="quiet_room",
                            file=None, status="skipped", spoken_word=None) for n in range(1, 5)]
        with self.assertRaisesRegex(ValueError, "guard slot"):
            validate(m)

    def test_freeze_and_slots(self):
        self.assertEqual(pair_for("P-7F3K", ["A", "B", "C"]), "B")
        root, m = self.fixture(manifest())
        for key, value in (("app_build", "other"), ("visit_plan_id", "A"),
                           ("wordlist_id", "draft")):
            (root / "manifest.json").write_text(json.dumps(dict(m, **{key: value})))
            with self.assertRaises(ValueError):
                list(visits(root.parent, REHEARSAL))
        (root / "manifest.json").write_text(json.dumps(m))
        with self.assertRaisesRegex(ValueError, "unapproved"):
            list(visits(root.parent, dict(REHEARSAL, parent_consent_version="other")))
        for status in ("incomplete", "refused"):
            m["blocks"][0]["status"] = status
            with self.assertRaisesRegex(ValueError, "completion|refusal"):
                validate(m)
        m["blocks"][0]["attempts"].append(dict(m["blocks"][0]["attempts"][0], n=6))
        with self.assertRaisesRegex(ValueError, "after final slot"):
            validate(m)

    def test_rating_integrity(self):
        p = build([self.fixture(manifest())])
        r = ratings(p)
        item = r["items"][0]
        item["play_attempted"] = False
        with self.assertRaisesRegex(ValueError, "contradict"):
            bind(p, r)
        del item["play_attempted"]
        item["plays"] = 0
        with self.assertRaisesRegex(ValueError, "playback"):
            bind(p, r)
        item.update(usable=False, verdict=None)
        with self.assertRaisesRegex(ValueError, "playback"):
            bind(p, r)
        item["play_attempted"] = True
        self.assertEqual(len(bind(p, r)), 5)
        item.update(usable=True, word_said="different_word", plays=1)
        self.assertEqual(len(bind(p, r)), 5)
        item["attempt_id"] = "different"
        with self.assertRaisesRegex(ValueError, "mismatched"):
            bind(p, r)
        del item["attempt_id"]
        item["item_id"] = "R9999"
        with self.assertRaisesRegex(ValueError, "mismatched"):
            bind(p, r)

    def test_real_bundle(self):
        wl = generate()
        for visit in (1, 2):
            m = manifest(visit)
            m["session_date"] = f"2026-12-{visit:02}"
            m["age_years"] = 7 + visit
            m["age_band"] = "6-8" if visit == 1 else "9-12"
            prefix = f"P-7F3K-v{visit}-"
            plans = wl["visit_plans"][visit+1]["words"]
            entries = {e["word"]: e for e in wl["words"]}
            m["blocks"].append(dict(entries[plans[1]], kind="practice", block_id="B2",
                                    status="refused", attempts=[dict(n=1, attempt_id=prefix+"B2-a1",
                                                                    status="skipped", file=None)]))
            for n, e in enumerate(wl["anchor_words"][(visit-1)*4:visit*4], 1):
                aid = f"{prefix}A{n}-a1"
                m["anchors"].append(dict(e, kind="anchor", block_id=f"A{n}", status="complete",
                                         attempts=[dict(n=1, attempt_id=aid, status="recorded",
                                                        duration_s=.6, file=f"audio/{aid}.wav")]))
            for idx, (kind, script) in enumerate([("wrong_word", "moon"), ("wrong_word", "bed"),
                                                  ("quiet_room", None), ("clap", None)]):
                g = dict(wl["guard_words"][idx % 2])
                aid = f"{prefix}G{idx+1}"
                g.update(type=kind, spoken_word=script, prompted_word=g.pop("word"), guard_id=aid,
                         file=f"audio/{aid}.wav", status="recorded")
                m["guards"].append(g)
            self.fixture(m)
        exports = self.folder / "exports"
        data = list(visits(exports, REHEARSAL))
        for field, value in (("spoken_word", "other"), ("type", "clap"), ("guard_id", "P-7F3K-v2-G5")):
            invalid = copy.deepcopy(m)
            invalid["guards"][0][field] = value
            (data[-1][0] / "manifest.json").write_text(json.dumps(invalid))
            with self.assertRaises(ValueError):
                list(visits(exports, REHEARSAL))
        invalid = copy.deepcopy(m)
        invalid["anchors"][0].update(wl["anchor_words"][0])
        (data[-1][0] / "manifest.json").write_text(json.dumps(invalid))
        with self.assertRaisesRegex(ValueError, "word in slot"):
            list(visits(exports, REHEARSAL))
        (data[-1][0] / "manifest.json").write_text(json.dumps(m))
        args = [sys.executable, "-m", "cadence_model.pilot_plan", str(exports)]
        for role in ("primary", "second"):
            path = self.folder / (role + ".json")
            extra = ["--primary-ratings", str(self.folder / "primary-ratings")] if role == "second" else []
            subprocess.run(args + [str(path), "--rehearsal"] + extra, check=True)
            plan = load(path)
            public = load(self.folder / ("listening-" + plan["plan_id"]) / "listening.json")
            (self.folder / (role+"-ratings")).write_text(json.dumps(ratings(public)))
        out = self.folder / "report"
        subprocess.run([sys.executable, "-m", "cadence_model.pilot_eval", str(exports),
                        str(self.folder/"primary-ratings"), str(self.folder/"second-ratings"),
                        str(out), "--rehearsal"], check=True)
        report = json.loads(out.read_text())
        self.assertEqual(len(report["attempts"]), 26)
        self.assertEqual(report["double_rated_blocks"], 2)
        counts = report["totals_by_stratum"]["natural"]
        for key, expected in (("complete", 2), ("refused", 2), ("wrong_word", 4), ("nonspeech", 4)):
            self.assertEqual(counts[key], expected)
        self.assertTrue(all("quality" in row and "session_evidence" in row and "word_match" in row
                            for row in report["attempts"].values()))
