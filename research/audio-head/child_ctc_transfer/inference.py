"""Run a frozen research ensemble on a local, mono 16 kHz WAV."""
import argparse
import json
from pathlib import Path

import numpy as np
from scipy.io import wavfile
import torch

from .data import WEIGHT_SHA256, sha256
from .evaluate import load_ensemble
from .features import forward, load_model, tensors
from .freeze import verified_lock
from .train import ARMS, collapse

MAX_SAMPLES = 45 * 16000


def read_wav(path):
    rate, values = wavfile.read(path, mmap=True)
    if rate != 16000 or values.ndim != 1 or not 400 <= len(values) <= MAX_SAMPLES:
        raise ValueError("Provide a mono 16 kHz WAV between 25 ms and 45 seconds")
    if values.dtype == np.int16:
        samples = values.astype(np.float32) / 32768
    elif values.dtype == np.float32:
        samples = values
    else:
        raise ValueError("Provide signed PCM16 or float32 WAV")
    if not np.isfinite(samples).all() or not np.any(samples):
        raise ValueError("WAV must contain finite, nonzero samples")
    return samples


def infer_samples(samples, extractor_model, processor, models, device):
    length = (len(samples) - 400) // 320 + 1
    frames = (length + 31) // 32 * 32
    inputs = tensors([samples], (frames - 1) * 320 + 719, processor)
    hidden, _ = forward(extractor_model, inputs, device)
    # Match the evaluation cache's precision and mask padded positions.
    values = hidden.half().to(device=device, dtype=torch.float32)
    values[:, :, length:] = 0
    lengths = torch.tensor([length], device=device)
    with torch.inference_mode():
        probabilities = torch.stack([model(values, lengths).cpu().softmax(-1) for model in models])
    if not torch.isfinite(probabilities).all():
        raise ValueError("Nonfinite recognition probabilities")
    greedy = probabilities.mean(dim=0)[0, :length].argmax(-1).tolist()
    return {"phones": collapse(greedy), "frames": length, "samples": len(samples)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("audio", type=Path)
    parser.add_argument("lock", type=Path)
    parser.add_argument("--arm", required=True, choices=(*ARMS, "augmented", "upper", "ranked"))
    parser.add_argument("--device", choices=("cpu", "mps"), default="cpu")
    args = parser.parse_args()
    torch.set_num_threads(4 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    samples = read_wav(args.audio)
    proof = verified_lock(args.lock)
    extractor_model, processor = load_model(args.device)
    models = load_ensemble(args.arm, proof["heads"][args.arm], args.device)
    result = infer_samples(samples, extractor_model, processor, models, args.device)
    print(json.dumps(dict(result, ensemble=args.arm, encoder_sha256=WEIGHT_SHA256,
                          checkpoint_lock_sha256=sha256(args.lock))))


if __name__ == "__main__":
    main()
