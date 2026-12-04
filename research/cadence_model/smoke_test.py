"""Smoke test a running service: health, a public 'bread' fixture, and error cases.

    python -m cadence_model.smoke_test [--url http://127.0.0.1:8765] [--wav path]
"""
import argparse
import io
import json
from pathlib import Path
import urllib.error
import urllib.request
import uuid

import numpy as np
from scipy.io import wavfile

REPO = Path(__file__).resolve().parents[2]
FIXTURE = REPO / "work/pasketti-app-20261201/public_bread.wav"


def post(url, audio, request):
    boundary = uuid.uuid4().hex
    body = b"".join([
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"a.wav\"\r\n"
        f"Content-Type: audio/wav\r\n\r\n".encode(), audio, b"\r\n",
        f"--{boundary}\r\nContent-Disposition: form-data; name=\"request\"\r\n"
        f"Content-Type: application/json\r\n\r\n".encode(), json.dumps(request).encode(), b"\r\n",
        f"--{boundary}--\r\n".encode()])
    req = urllib.request.Request(url + "/v1/analyze", data=body, method="POST",
                                 headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def wav_bytes(x, rate=16000):
    buf = io.BytesIO()
    wavfile.write(buf, rate, x)
    return buf.getvalue()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:8765")
    ap.add_argument("--wav", type=Path, default=FIXTURE)
    args = ap.parse_args()
    with urllib.request.urlopen(args.url + "/v1/health", timeout=10) as r:
        health = json.loads(r.read())
    assert health["ok"] is True, health
    print("health", health)
    audio = args.wav.read_bytes()
    bread = {"word": "bread", "pronunciation": ["B", "R", "EH", "D"],
             "targets": [{"index": 1, "phone": "R"}, {"index": 0, "phone": "B"}], "age": 7}
    status, res = post(args.url, audio, bread)
    print("bread", status, json.dumps(res, indent=1))
    assert status == 200 and res["quality"]["usable"] and res["word_match"]["matched"], res
    assert {t["index"] for t in res["targets"]} == {0, 1}
    assert res["overall"] in ("correct", "try_again", "unsure")
    # Wrong prompt: the same audio scored against "fish" should not match.
    status, wrong = post(args.url, audio, {"word": "fish", "pronunciation": ["F", "IH", "SH"],
                                           "targets": [{"index": 0, "phone": "F"}]})
    print("wrong prompt", status, wrong["word_match"], wrong["overall"])
    assert wrong["targets"][0]["verdict"] == "unsure", wrong
    # Resampled 44.1 kHz copy of the fixture is accepted.
    rate, x = wavfile.read(args.wav)
    from scipy.signal import resample_poly
    x44 = resample_poly(x.astype(np.float32) / 32768, 441, 160).astype(np.float32)
    status, res44 = post(args.url, wav_bytes(x44, 44100), bread)
    print("44.1k", status, res44["quality"]["usable"], res44["word_match"], [t["verdict"] for t in res44["targets"]])
    assert status == 200
    # Silence -> unusable (too_quiet or no_speech).
    status, silent = post(args.url, wav_bytes(np.zeros(16000, np.float32)), bread)
    print("silence", status, silent["quality"])
    assert status == 200 and not silent["quality"]["usable"]
    # Bad requests.
    status, err = post(args.url, audio, {"word": "bread", "pronunciation": ["B", "R"], "targets": [{"index": 5}]})
    print("bad index", status, err)
    assert status == 400 and err["error"] == "invalid_request"
    status, err = post(args.url, b"not a wav", bread)
    print("bad audio", status, err)
    assert status == 400 and err["error"] == "invalid_audio"
    # Targets are required.
    status, err = post(args.url, audio, {"word": "bread", "pronunciation": ["B", "R", "EH", "D"]})
    print("missing targets", status, err)
    assert status == 400 and err["error"] == "invalid_request"
    # Vowel (unsupported) target -> unsure, consonant target still scored.
    status, vow = post(args.url, audio, {"word": "bread", "pronunciation": ["B", "R", "EH", "D"],
                                         "targets": [{"index": 2, "phone": "EH"}, {"index": 1, "phone": "R"}]})
    print("vowel target", status, [(t["expected"], t["verdict"]) for t in vow["targets"]])
    assert status == 200 and vow["targets"][0]["verdict"] == "unsure" and vow["targets"][0]["heard"] is None
    # Unknown phone -> 400.
    status, err = post(args.url, audio, {"pronunciation": ["B", "R", "EH", "D"], "targets": [{"index": 1, "phone": "QQ"}]})
    print("unknown phone", status, err)
    assert status == 400
    # Error verdicts never name an unvalidated substitute.
    for res_ in (res, wrong, res44, vow):
        for t in res_["targets"]:
            if t["verdict"] != "correct":
                assert t["pattern"] in (None, "fronting", "gliding"), t
    print("SMOKE OK")


if __name__ == "__main__":
    main()
