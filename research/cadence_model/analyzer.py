"""End-to-end analysis implementing CONTRACT.md v1 (model + scorer + gates)."""
import io
import json
import math
from pathlib import Path
import time

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly

from .decode import greedy
from .lexicon import align
from .phones import CONSONANTS, normalize_arpabet
from .quality import signal_quality, speech_evidence, utterance_ll
from .score import free_decode, gop_features


class RequestError(ValueError):
    def __init__(self, code, message, status=400):
        super().__init__(message)
        self.code, self.status = code, status


def read_wav(payload):
    if len(payload) > 20_000_000:
        raise RequestError("audio_too_large", "Audio must be under 20 MB", 413)
    try:
        rate, x = wavfile.read(io.BytesIO(payload))
    except Exception as e:  # scipy raises ValueError / various on bad headers
        raise RequestError("invalid_audio", f"Could not read WAV: {e}")
    if x.dtype == np.int16:
        x = x.astype(np.float32) / 32768
    elif x.dtype == np.int32:
        x = x.astype(np.float32) / 2 ** 31
    elif x.dtype == np.uint8:
        x = (x.astype(np.float32) - 128) / 128
    elif x.dtype in (np.float32, np.float64):
        x = x.astype(np.float32)
    else:
        raise RequestError("invalid_audio", f"Unsupported WAV sample type {x.dtype}")
    if x.ndim == 2:
        x = x.mean(1)
    if not len(x):
        raise RequestError("invalid_audio", "WAV has no samples")
    if not np.isfinite(x).all():
        raise RequestError("invalid_audio", "WAV contains non-finite samples")
    if rate != 16000:
        g = math.gcd(int(rate), 16000)
        x = resample_poly(x, 16000 // g, int(rate) // g).astype(np.float32)
    return x


def parse_request(obj):
    if not isinstance(obj, dict):
        raise RequestError("invalid_request", "request must be a JSON object")
    pron = obj.get("pronunciation")
    if not isinstance(pron, list) or not pron:
        raise RequestError("invalid_request", "pronunciation must be a non-empty list of ARPAbet phones")
    try:
        pron = [normalize_arpabet(str(p)) for p in pron]
    except ValueError as e:
        raise RequestError("invalid_request", str(e))
    if "DX" in pron:
        raise RequestError("invalid_request", "Use T or D instead of DX in pronunciation")
    targets = obj.get("targets")
    if not isinstance(targets, list) or not targets:
        raise RequestError("invalid_request", "targets must be a non-empty list of {index, phone}")
    clean = []
    for t in targets:
        if not isinstance(t, dict) or not isinstance(t.get("index"), int):
            raise RequestError("invalid_request", "each target needs an integer index")
        i = t["index"]
        if not 0 <= i < len(pron):
            raise RequestError("invalid_request", f"target index {i} is outside pronunciation")
        try:
            phone = normalize_arpabet(str(t["phone"])) if "phone" in t else pron[i]
        except ValueError as e:
            raise RequestError("invalid_request", str(e))
        if phone != pron[i]:
            raise RequestError("invalid_request", f"target phone {t['phone']} does not match pronunciation[{i}]")
        clean.append(i)
    return {"word": str(obj.get("word", "")), "pronunciation": pron, "targets": clean,
            "age": obj.get("age")}


def _agrees(f):
    """Free decoding hears the same competitor the GOP scorer ranked first (v3 identity rule)."""
    alt = f["best_alt"]
    if alt == "<del>":
        return f.get("free_label") == "deletion"
    return f.get("free_heard") == alt or (alt in ("T", "DX") and f.get("free_heard") in ("T", "DX"))


class Analyzer:
    def __init__(self, bundle):
        """bundle: directory with bundle.json naming model checkpoints, scorer.json, gates.json."""
        from .infer import load_models
        bundle = Path(bundle)
        meta = json.loads((bundle / "bundle.json").read_text())
        self.model_version = meta["model_version"]
        self.models = load_models(",".join(str((bundle / p).resolve()) for p in meta["models"]))
        self.scorer = json.loads((bundle / "scorer.json").read_text())
        self.gates = json.loads((bundle / "gates.json").read_text())
        self.meta = meta

    def logprobs(self, x):
        from .infer import logprobs
        return logprobs(self.models, [x])[0]

    def p_error(self, f):
        from .mdd import matrix
        s = self.scorer
        X = matrix([f])[0]
        if s.get("kind") == "gbdt":
            from .gbdt_json import predict
            return float(predict(s["gbdt"], X[None, :])[0])
        z = s["bias"] + float(np.dot((X - np.asarray(s["mean"])) / np.asarray(s["scale"]), s["coef"]))
        return 1 / (1 + math.exp(-z))

    def analyze(self, payload, request, lp=None):
        """``lp``: optional precomputed log-posteriors for this exact audio (batch evaluation only)."""
        t0 = time.time()
        req = parse_request(request)
        x = read_wav(payload)
        g = self.gates
        sq = signal_quality(x)
        reason = None
        if sq["duration_s"] < g["signal"]["min_duration_s"]:
            reason = "too_short"
        elif sq["duration_s"] > g["signal"]["max_duration_s"]:
            reason = "too_long"
        lp = (lp if lp is not None else self.logprobs(x)) if reason is None else None
        ev = speech_evidence(lp) if lp is not None else {"speech_frames": 0.0, "decoded_phones": 0}
        speech = self.speech_detected(ev, lp) if lp is not None else False
        too_quiet = sq["level_dbfs"] < g["signal"]["min_level_dbfs"]
        clipped = sq["clip_fraction"] > g["signal"]["max_clip_fraction"]
        if reason is None:
            if clipped:
                reason = "clipped"
            elif too_quiet:
                reason = "too_quiet"
            elif not speech:
                reason = "no_speech"
            elif sq["snr_db"] < g["signal"]["min_snr_db"]:
                reason = "noisy"
        quality = {"duration_s": sq["duration_s"], "speech_detected": bool(speech), "too_quiet": bool(too_quiet),
                   "clipped": bool(clipped), "snr_db": sq["snr_db"], "usable": reason is None, "reason": reason}
        pron = req["pronunciation"]
        response = {"model_version": self.model_version, "quality": quality, "heard": [],
                    "word_match": {"score": 0.0, "matched": False}, "targets": [], "overall": "unsure"}
        if lp is None or reason is not None:
            response["targets"] = [self.unsure(i, pron) for i in req["targets"]]
            response["timing_ms"] = round((time.time() - t0) * 1000)
            return response
        from .match import match_features, score as match_score
        m = g["word_match"]
        score = float(match_score(m, match_features(lp, pron, req["targets"]))[0])
        matched = score >= m["threshold"]
        response["word_match"] = {"score": round(score, 3), "matched": bool(matched)}
        response["heard"] = self.heard(lp, pron)
        if not matched:
            response["targets"] = [self.unsure(i, pron) for i in req["targets"]]
            response["timing_ms"] = round((time.time() - t0) * 1000)
            return response
        supported = [i for i in req["targets"] if pron[i] in CONSONANTS]
        feats, _, _ = gop_features(lp, pron, supported, [0] * len(pron)) if supported else ([], None, None)
        free, _ = free_decode(lp, pron)
        for f in feats:
            fd = free[f["index"]]
            f.update(free_label=fd["label"], free_heard=fd["heard"], free_conf=fd["confidence"])
        # v3: an error verdict needs a stronger word match than a correct verdict (gates.json
        # word_match.threshold_error); without it the error becomes "unsure". v2.1 has no such key.
        strong = score >= m.get("threshold_error", m["threshold"])
        by_index = {f["index"]: self.verdict(f, pron, strong) for f in feats}
        results = [by_index[i] if i in by_index else self.unsure(i, pron) for i in req["targets"]]
        response["targets"] = results
        verdicts = [r["verdict"] for r in results]
        if verdicts and all(v == "correct" for v in verdicts):
            response["overall"] = "correct"
        elif any(v in ("substitution", "distortion", "omission") for v in verdicts):
            response["overall"] = "try_again"
        response["timing_ms"] = round((time.time() - t0) * 1000)
        return response

    def speech_detected(self, ev, lp):
        sg = self.gates["speech"]
        if "coef" in sg:
            from .quality import speech_features
            feats = speech_features(lp)
            z = sg["bias"] + float(np.dot((np.asarray(feats) - sg["mean"]) / sg["scale"], sg["coef"]))
            return 1 / (1 + math.exp(-z)) >= sg["threshold"]
        return ev["speech_frames"] >= sg["min_speech_frames"] and ev["decoded_phones"] >= sg["min_phones"]

    @staticmethod
    def unsure(i, pron):
        return {"index": i, "expected": pron[i], "heard": None, "verdict": "unsure", "pattern": None,
                "confidence": 0.0, "start": None, "end": None}

    def heard(self, lp, pron):
        from .score import widen
        hyp = greedy(lp)
        wide = widen([(h["first"], h["last"]) for h in hyp], lp.shape[0])
        for h, (a, b) in zip(hyp, wide):
            h["start"], h["end"] = round(a * 0.02, 3), round((b + 1) * 0.02, 3)
        pairs, _ = align(pron, [h["phone"] for h in hyp])
        canon_for = {hi: ci for ci, hi in pairs if ci is not None and hi is not None}
        out = []
        for k, h in enumerate(hyp):
            phone = h["phone"]
            if phone == "DX":
                ci = canon_for.get(k)
                phone = pron[ci] if ci is not None and pron[ci] in ("T", "D") else "T"
            out.append({"phone": phone, "start": h["start"], "end": h["end"],
                        "confidence": round(h["confidence"], 3)})
        return out

    def class_threshold(self, phone):
        for c in self.scorer["classes"].values():
            if phone in c["phones"]:
                return c["threshold_error"]
        return None

    def correct_threshold(self, phone):
        """Per-class threshold_correct when the scorer has one (v3), else the global one (v2.1)."""
        for c in self.scorer["classes"].values():
            if phone in c["phones"] and c.get("threshold_correct") is not None:
                return c["threshold_correct"]
        return self.scorer["threshold_correct"]

    def named(self, expected, heard):
        """Return (heard, pattern) only for substitution identities validated in scorer.json."""
        for pat, spec in self.scorer.get("named_patterns", {}).items():
            if heard in spec.get(expected, []):
                return ("T" if heard == "DX" else heard), (None if pat == "substitution" else pat)
        return None, None

    def verdict(self, f, pron, strong_match=True):
        s = self.scorer
        p = self.p_error(f)
        expected = f["phone"]
        base = {"index": f["index"], "expected": expected, "start": f["start"], "end": f["end"]}
        t_err = self.class_threshold(expected)
        if t_err is not None and p >= t_err and not strong_match:
            return {**base, "heard": None, "verdict": "unsure", "pattern": None, "confidence": round(p, 3)}
        if t_err is not None and p >= t_err:
            # Error verdict. A specific substitute, omission and pattern are reported only when validated.
            if s.get("identity_requires_free_agreement") and not _agrees(f):
                return {**base, "heard": None, "verdict": "substitution", "pattern": None,
                        "confidence": round(p, 3)}
            if f["best_alt"] == "<del>" and expected in s.get("omission_phones", []):
                return {**base, "heard": None, "verdict": "omission",
                        "pattern": "cluster_reduction" if f.get("cluster") else "deletion",
                        "confidence": round(p, 3)}
            heard, name = (None, None) if f["best_alt"] == "<del>" else self.named(expected, f["best_alt"])
            return {**base, "heard": heard, "verdict": "substitution", "pattern": name,
                    "confidence": round(p, 3)}
        if p < self.correct_threshold(expected):
            return {**base, "heard": expected, "verdict": "correct", "pattern": None,
                    "confidence": round(1 - p, 3)}
        return {**base, "heard": None, "verdict": "unsure", "pattern": None,
                "confidence": round(max(p, 1 - p), 3)}
