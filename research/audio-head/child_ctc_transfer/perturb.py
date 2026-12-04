"""Deterministic research perturbations that preserve an interval's sample count."""
import hashlib

import numpy as np
from scipy.signal import lfilter

TRAIN_VIEW = "train-room-colored"
DEV_VIEWS = ("dev-white-15", "dev-room-colored-10")
VIEWS = (TRAIN_VIEW, *DEV_VIEWS)


def perturb(samples, digest, view):
    if view not in VIEWS:
        raise ValueError("Unknown recorded waveform perturbation")
    key = hashlib.sha256(f"cadence-ctc-stress-v1:{view}:{digest}".encode()).digest()
    rng = np.random.default_rng(int.from_bytes(key[:8], "big"))
    signal = samples.astype(np.float64)
    if view == TRAIN_VIEW:
        snr = rng.uniform(8, 22)
        reflections = ((11, .16), (29, .08))
    elif view == DEV_VIEWS[0]:
        snr = 15
        reflections = ()
    else:
        snr = 10
        reflections = ((17, .22), (43, .11), (71, .06))
    for delay, gain in reflections:
        offset = 16 * delay
        if offset < len(signal):
            signal[offset:] += gain * samples[:-offset]

    noise = rng.standard_normal(len(samples))
    if view == TRAIN_VIEW:
        noise = lfilter([1], [1, -.85], noise)
    elif view == DEV_VIEWS[1]:
        noise = lfilter([1, -.7], [1], noise)
    signal_energy = np.mean(signal ** 2)
    noise_energy = np.mean(noise ** 2)
    scaled_noise = noise * np.sqrt(signal_energy / (noise_energy * 10 ** (snr / 10)))
    return (signal + scaled_noise).astype(np.float32)


def alternate(clean, augmented, clips, epoch):
    if augmented is None:
        return clean
    return {clip.id: (augmented if (int(clip.digest[-1], 16) + epoch) % 2 else clean)[clip.id]
            for clip in clips}
