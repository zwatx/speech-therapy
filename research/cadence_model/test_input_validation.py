"""Run with the offline research environment from research/ (see smoke_test)."""
import hashlib
import io
import json
import threading
import unittest
from email.message import Message
from unittest.mock import Mock, patch

import numpy as np

from .analyzer import Analyzer, RequestError, SUPPORTED_RATES, parse_request, read_wav
from .server import Handler, MAX_BODY
from .smoke_test import FIXTURE, REPO, wav_bytes


REQUEST = {"word": "bread", "pronunciation": ["B", "R", "EH", "D"],
           "targets": [{"index": 1, "phone": "R"}, {"index": 0, "phone": "B"}]}


class InputTests(unittest.TestCase):
    def test_prompt(self):
        for field in REQUEST:
            with self.subTest(missing=field), self.assertRaises(RequestError):
                parse_request({k: v for k, v in REQUEST.items() if k != field})
        for field, values in {
            "word": [None, "", " ", 3, "w" * 129],
            "pronunciation": [[], "B", ["B"] * 21, [None], ["B" * 9], ["DX"], ["QQ"]],
            "targets": [[], "B", [{}], [None], REQUEST["targets"] * 11, REQUEST["targets"] * 2,
                        [{"index": 1}], [{"phone": "R"}],
                        *[[{"index": i, "phone": "R"}] for i in (-1, 4, True, 1.0)],
                        *[[{"index": 1, "phone": p}] for p in (None, "B" * 9, "QQ", "B")]],
        }.items():
            for value in values:
                with self.subTest(field=field, value=value), self.assertRaises(RequestError) as e:
                    parse_request({**REQUEST, field: value})
                self.assertEqual((e.exception.status, e.exception.code), (400, "invalid_request"))

    def test_audio_limits(self):
        with patch("cadence_model.analyzer.resample_poly", side_effect=AssertionError):
            for rate, x in [(7999, [1]), (16001, [1]), (48001, [1]), (8000, []),
                            (8000, [[1, 2, 3]]), (8000, np.zeros(120 * 8000 + 1))]:
                with self.subTest(rate=rate, shape=np.shape(x)), self.assertRaises(RequestError):
                    read_wav(wav_bytes(np.array(x, np.int16), rate), 15)
            for payload in (bytes(20_000_001), b"bad", wav_bytes(np.array([np.nan]))):
                with self.assertRaises(RequestError):
                    read_wav(payload, 15)

    def test_invalid_overlong_signal(self):
        samples = np.zeros(16 * 8000, np.float32)
        samples[-1] = np.nan
        with self.assertRaisesRegex(RequestError, "non-finite"):
            read_wav(wav_bytes(samples, 8000), 15)

    def test_invalid_resampled_signal(self):
        with patch("cadence_model.analyzer.resample_poly", return_value=np.array([np.inf])):
            with self.assertRaisesRegex(RequestError, "resampling range"):
                read_wav(wav_bytes(np.array([1], np.int16), 8000), 15)

    def test_supported_rates_and_channels(self):
        for rate in SUPPORTED_RATES:
            for shape in ((rate,), (rate, 2)):
                with self.subTest(rate=rate, channels=len(shape)):
                    x, duration = read_wav(wav_bytes(np.zeros(shape, np.int16), rate), 15)
                    self.assertEqual((x.shape, duration), ((16000,), 1))

    def test_overlong_skips_dsp(self):
        a = Analyzer.__new__(Analyzer)
        a.model_version = "test"
        a.gates = {"signal": {"max_duration_s": 15}}
        with patch("cadence_model.analyzer.signal_quality", side_effect=AssertionError), \
             patch("cadence_model.analyzer.resample_poly", side_effect=AssertionError):
            response = a.analyze(wav_bytes(np.zeros(16 * 8000, np.int16), 8000), REQUEST)
        self.assertEqual(response["quality"]["reason"], "too_long")
        self.assertFalse(response["quality"]["usable"])
        self.assertEqual(response["quality"]["duration_s"], 16)
        self.assertTrue(all(t["verdict"] == "unsure" for t in response["targets"]))

    def test_upload_rejections(self):
        h = Handler.__new__(Handler)
        h.path = "/v1/analyze"
        h.uploads = threading.BoundedSemaphore(1)
        h.connection = Mock()
        h.send_json = Mock()
        for lengths, stream, seconds, busy, expected in [
            *((ls, None, 10, False, 400) for ls in ([], ["1", "1"], ["-1"], ["+1"],
                                                    ["0"], ["abc"], [str(MAX_BODY + 1)])),
            (["5"], io.BytesIO(b"x"), 10, False, 400),
            (["5"], Mock(read1=Mock(side_effect=TimeoutError)), 10, False, 400),
            (["5"], None, 0, False, 400),
            (["5"], None, 10, True, 503),
        ]:
            with self.subTest(lengths=lengths, busy=busy, seconds=seconds):
                h.headers = Message()
                for val in lengths:
                    h.headers["Content-Length"] = val
                h.rfile, h.upload_seconds = stream, seconds
                if busy:
                    self.assertTrue(h.uploads.acquire(blocking=False))
                h.do_POST()
                status, obj = h.send_json.call_args.args
                self.assertEqual(status, expected)
                self.assertEqual(set(obj), {"message", "error"})
                self.assertEqual(obj["error"], "busy" if busy else "invalid_request")
                if busy:
                    h.uploads.release()
                self.assertTrue(h.uploads.acquire(blocking=False))
                h.uploads.release()

    def test_invalid_json(self):
        h = Handler.__new__(Handler)
        h.path = "/v1/analyze"
        h.headers = Message()
        h.headers["Content-Length"] = "1"
        h.connection = Mock()
        h.send_json = Mock()
        h.analyzer = Analyzer.__new__(Analyzer)
        for raw in (b"\xff", b"{", b"[" * 1100 + b"]" * 1100, b"1" * 5000, bytes(16385)):
            h.rfile = io.BytesIO(b"x")
            with patch("cadence_model.server.parse_multipart", return_value={"audio": b"", "request": raw}):
                h.do_POST()
            status, obj = h.send_json.call_args.args
            self.assertEqual((status, obj["error"]), (400, "invalid_request"))

    def test_bundle_response_bytes(self):
        # Captured with the pre-change analyzer and the same public fixture.
        # The superseded scorer cannot process bread, so exercise its short-audio response.
        expected = {
            "bundle": "6bbe19d677390a9468fc62ddad162669409c1211efbc135ac717f850c74a6b5c",
            "bundle-v3": "34d318086783e6532abeda40641b0cd16e0075be1baf24d55da1d0b784ff20af",
            "bundle-v3-positive": "44823d8ca93183f3dc9bdfc6fa6553064885ea4713a52d7ab2ea63bc0894ffd3",
            "bundle-v1-superseded": "fe53baa87126a705e6ea5478e1c936ac00503224ab786d06e45204617f9076c9",
        }
        root = REPO / "work/cadence-rebuild-20261204/model"
        for name, digest in expected.items():
            with self.subTest(bundle=name):
                a = Analyzer(root / name)
                payload = (wav_bytes(np.zeros(100, np.int16)) if name == "bundle-v1-superseded"
                           else FIXTURE.read_bytes())
                response = a.analyze(payload, REQUEST)
                del response["timing_ms"]
                self.assertEqual(hashlib.sha256(json.dumps(response).encode()).hexdigest(), digest)
