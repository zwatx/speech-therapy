"""Waveform augmentation and deterministic noisy evaluation views."""
import hashlib
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.signal import fftconvolve, resample_poly

DEMAND = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/cache/demand"


def load_noise(name, channels=range(1, 17)):
    parts = []
    for ch in channels:
        rate, x = wavfile.read(DEMAND / name / f"ch{ch:02d}.wav")
        assert rate == 16000
        x = x.astype(np.float32) / (32768 if x.dtype == np.int16 else 1)
        parts.append(x)
    return parts


def mix_at_snr(signal, noise, snr_db):
    ps = np.mean(signal.astype(np.float64) ** 2) + 1e-10
    pn = np.mean(noise.astype(np.float64) ** 2) + 1e-10
    return (signal + noise * np.sqrt(ps / (pn * 10 ** (snr_db / 10)))).astype(np.float32)


def noise_segment(parts, length, rng):
    part = parts[rng.integers(len(parts))]
    if len(part) <= length:
        part = np.tile(part, length // len(part) + 1)
    start = rng.integers(0, len(part) - length + 1)
    return part[start:start + length]


def synthetic_rir(rng, rt60):
    length = int(16000 * min(rt60, 0.8))
    t = np.arange(length) / 16000
    rir = rng.standard_normal(length) * np.exp(-6.9 * t / rt60)
    rir[0] = 1.0
    return (rir / np.sqrt(np.sum(rir ** 2))).astype(np.float32)


class Augmenter:
    def __init__(self, noise_prob=0.5, snr=(5, 20), speed=(0.9, 1.0, 1.1), reverb_prob=0.2,
                 white_share=0.3, gain_db=6.0):
        self.kitchen = load_noise("DKITCHEN") if noise_prob > 0 else None
        self.noise_prob, self.snr, self.speed = noise_prob, snr, speed
        self.reverb_prob, self.white_share, self.gain_db = reverb_prob, white_share, gain_db

    def __call__(self, x, rng):
        if self.speed and len(self.speed) > 1:
            factor = self.speed[rng.integers(len(self.speed))]
            if factor != 1.0:
                # Faster speech (factor 1.1) -> fewer samples.
                up, down = {0.9: (10, 9), 1.1: (10, 11), 0.95: (20, 19), 1.05: (20, 21)}[factor]
                x = resample_poly(x, up, down).astype(np.float32)
        if self.reverb_prob and rng.random() < self.reverb_prob:
            rir = synthetic_rir(rng, rng.uniform(0.15, 0.6))
            y = fftconvolve(x, rir)[:len(x)]
            x = (y * (np.std(x) + 1e-8) / (np.std(y) + 1e-8)).astype(np.float32)
        if self.noise_prob and rng.random() < self.noise_prob:
            snr = rng.uniform(*self.snr)
            if rng.random() < self.white_share:
                noise = rng.standard_normal(len(x)).astype(np.float32)
            else:
                noise = noise_segment(self.kitchen, len(x), rng)
            x = mix_at_snr(x, noise, snr)
        if self.gain_db:
            x = x * np.float32(10 ** (rng.uniform(-self.gain_db, self.gain_db) / 20))
        return x


_EVAL_NOISE = {}


def eval_view(x, clip_id, view):
    """Deterministic evaluation views: clean, DLIVING-10, PCAFETER-10, white-10."""
    if view == "clean":
        return x
    name, snr = view.rsplit("-", 1)
    seed = int.from_bytes(hashlib.sha256(f"cadence-eval:{view}:{clip_id}".encode()).digest()[:8], "big")
    rng = np.random.default_rng(seed)
    if name == "white":
        noise = rng.standard_normal(len(x)).astype(np.float32)
    else:
        if name not in _EVAL_NOISE:
            _EVAL_NOISE[name] = load_noise(name)
        noise = noise_segment(_EVAL_NOISE[name], len(x), rng)
    return mix_at_snr(x, noise, float(snr))
