"""Offline CPU inference with the evaluated December Pasketti temporal heads."""
import hashlib
import json
import os
from pathlib import Path
from typing import NamedTuple

import torch
from transformers import Wav2Vec2FeatureExtractor, WavLMForCTC

from .data import SEEDS, sha256
from .features import HIDDEN_SIZE, LAYERS, tensors
from .train import load_weights, predict

MODEL_ID = "local-pasketti-temporal-ensemble"
LOCK_SHA256 = "fdcb693844d7d241a8fcbcc034eee4e5c0aec25bf073f202c10b91e47b7d416b"
ENCODER_FILES = {
    "model.safetensors": "5b3eb5a1b7e03e25dc816ae891f18eeffa239d715a5868010b07973a077b5134",
    "config.json": "114f306a615f712917901943e05e1d3d7fa3ee7ae02afbfdaa8387f4f8f585d0",
    "preprocessor_config.json": "ffc72f475cd79680d5d659fbaefc691cdbcee5c9703a15faf708a5e91452a8d8",
}


class InputClip(NamedTuple):
    id: str
    frames: int


class PaskettiRecognizer:
    def __init__(self, encoder: Path, lock: Path):
        if any(os.environ.get(key) != "1" for key in ("HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE")):
            raise ValueError("Run with HF_HUB_OFFLINE=1 and TRANSFORMERS_OFFLINE=1")
        lock_bytes = lock.read_bytes()
        if hashlib.sha256(lock_bytes).hexdigest() != LOCK_SHA256:
            raise ValueError("Expected the evaluated Pasketti checkpoint lock")
        records = json.loads(lock_bytes)["runs"]
        if [record["seed"] for record in records] != list(SEEDS):
            raise ValueError("Unexpected adapted checkpoint set")

        checkpoints = [lock.parent / f"temporal-{seed}/refit.safetensors" for seed in SEEDS]
        for path, record in zip(checkpoints, records, strict=True):
            if sha256(path) != record["checkpoint"]:
                raise ValueError(f"Adapted head differs from evaluated weights: {path}")
        for filename, expected in ENCODER_FILES.items():
            if sha256(encoder / filename) != expected:
                raise ValueError(f"Pasketti encoder file differs from evaluated weights: {filename}")

        model, info = WavLMForCTC.from_pretrained(
            encoder, local_files_only=True, use_safetensors=True, trust_remote_code=False,
            dtype=torch.float32, output_loading_info=True,
        )
        if any(info.get(key) for key in ("missing_keys", "unexpected_keys", "mismatched_keys", "error_msgs")):
            raise ValueError("Pasketti model weights did not load exactly")
        self.model = model.eval().requires_grad_(False)
        self.processor = Wav2Vec2FeatureExtractor.from_pretrained(encoder, local_files_only=True)
        self.heads = [load_weights("temporal", path, "cpu") for path in checkpoints]

    @torch.inference_mode()
    def __call__(self, samples):
        count = (len(samples) - 400) // 320 + 1
        clip = InputClip("preview", count)
        padded = (count + 31) // 32 * 32
        # Keep the same raw-sample padding and float16 feature round trip as evaluation.
        inputs = tensors([samples], (padded - 1) * 320 + 719, self.processor)
        output = self.model(**inputs, output_hidden_states=True)
        states = torch.stack([output.hidden_states[layer] for layer in LAYERS])
        if states.shape != (len(LAYERS), 1, padded, HIDDEN_SIZE):
            raise ValueError("Unexpected Pasketti frame dimensions")
        frames = states[:, 0, :count].to(torch.float16).contiguous().numpy()
        predictions, _ = predict(self.heads, [clip], {clip.id: frames}, "cpu")
        return {"phones": predictions[clip.id], "frames": count, "samples": len(samples)}
