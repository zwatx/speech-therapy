"""Serve an evaluated recognizer to the Debug simulator."""
import argparse
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import io
import json
from pathlib import Path
import wave

import numpy as np
import torch

from .data import sha256
from .evaluate import load_ensemble
from .features import load_model
from .freeze import verified_lock
from .inference import infer_samples

HOST = "127.0.0.1"
PORT = 8796
ARM = "augmented"
MODEL = "jibo-noise-trained-temporal-v1"
LOCK_SHA256 = "da06cfa518fd45d5db2c44a295dad19d32e9a554992245aac4d4d25d84540294"
MAX_BODY = 132_000
MAX_SAMPLES = 64_000


def decode_wav(body):
    with wave.open(io.BytesIO(body), "rb") as source:
        frames = source.getnframes()
        if ((source.getframerate(), source.getnchannels(), source.getsampwidth()) != (16000, 1, 2)
                or not 400 <= frames <= MAX_SAMPLES):
            raise ValueError("Expected a 16 kHz mono PCM16 WAV between 25 ms and four seconds")
        samples = np.frombuffer(source.readframes(frames), dtype="<i2")
        if len(samples) != frames or not np.any(samples):
            raise ValueError("WAV is incomplete or silent")
        return samples.astype(np.float32) / 32768


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(8)

    def log_message(self, *args):
        pass

    def reply(self, status, data):
        payload = json.dumps(data, allow_nan=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if self.path != "/v1/phonemes":
            return self.reply(404, {"error": "unknown_route"})
        if (self.headers.get_all("Host") != [f"{HOST}:{self.server.server_port}"]
                or "Origin" in self.headers or "Transfer-Encoding" in self.headers):
            return self.reply(403, {"error": "loopback_client_required"})
        if self.headers.get_all("Content-Type") != ["audio/wav"]:
            return self.reply(415, {"error": "wav_required"})
        lengths = self.headers.get_all("Content-Length", [])
        if (len(lengths) != 1 or not lengths[0].isascii() or not lengths[0].isdecimal()
                or len(lengths[0]) > 6 or not 44 < int(lengths[0]) <= MAX_BODY):
            return self.reply(400, {"error": "invalid_recording"})
        try:
            body = self.rfile.read(int(lengths[0]))
            if len(body) != int(lengths[0]):
                raise ValueError("Request ended early")
            samples = decode_wav(body)
        except (EOFError, OSError, ValueError, wave.Error):
            return self.reply(400, {"error": "invalid_recording"})
        try:
            result = self.server.recognize(samples)
        except (RuntimeError, ValueError):
            return self.reply(503, {"error": "model_unavailable"})
        self.reply(200, {**result, "audioSHA256": hashlib.sha256(body).hexdigest(),
                         "model": self.server.model_id, "checkpointLockSHA256": self.server.lock_sha256})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lock", type=Path)
    parser.add_argument("--pasketti-model", type=Path, help="Local Pasketti encoder directory")
    args = parser.parse_args()
    torch.set_num_threads(2)
    torch.set_num_interop_threads(1)
    with HTTPServer((HOST, PORT), Handler) as server:
        if args.pasketti_model is not None:
            from . import pasketti

            server.recognize = pasketti.PaskettiRecognizer(args.pasketti_model, args.lock)
            server.model_id = pasketti.MODEL_ID
            server.lock_sha256 = pasketti.LOCK_SHA256
        else:
            if sha256(args.lock) != LOCK_SHA256:
                raise ValueError("Expected the evaluated JIBO checkpoint lock")
            proof = verified_lock(args.lock)
            model, processor = load_model("cpu")
            heads = load_ensemble(ARM, proof["heads"][ARM], "cpu")
            server.recognize = lambda samples: infer_samples(samples, model, processor, heads, "cpu")
            server.model_id = MODEL
            server.lock_sha256 = LOCK_SHA256
        print(f"Cadence phoneme preview listening on {HOST}:{PORT} ({server.model_id})", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
