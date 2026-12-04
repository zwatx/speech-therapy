"""Extract three XLS-R layers from individually normalized public JIBO clips."""
import argparse
import json
import os
from pathlib import Path
import time

import numpy as np
import torch
from transformers import Wav2Vec2FeatureExtractor, Wav2Vec2ForCTC

from mdd_v1 import xlsr_timit
from .data import (MODEL, WEIGHT_SHA256, check_disjoint, load_samples, load_split,
                   make_batches, sha256, write_json)

from .freeze import verified_lock
from .perturb import DEV_VIEWS, TRAIN_VIEW, VIEWS, perturb

LAYERS = (12, 20, 24)
HIDDEN_SIZE = 1024


def load_model(device):
    if os.environ.get("HF_HUB_OFFLINE") != "1" or os.environ.get("TRANSFORMERS_OFFLINE") != "1":
        raise ValueError("Run with HF_HUB_OFFLINE=1 and TRANSFORMERS_OFFLINE=1")
    if sha256(MODEL / "model.safetensors") != WEIGHT_SHA256:
        raise ValueError("XLS-R starting weights differ from the frozen revision")
    xlsr_timit.validate_metadata(**{
        key: json.loads((MODEL / filename).read_text())
        for key, filename in (
            ("config", "config.json"), ("vocab", "vocab.json"),
            ("added_tokens", "added_tokens.json"), ("tokenizer", "tokenizer_config.json"),
            ("preprocessor", "preprocessor_config.json"),
        )
    })
    model, info = Wav2Vec2ForCTC.from_pretrained(
        MODEL, local_files_only=True, use_safetensors=True, trust_remote_code=False,
        attn_implementation="eager", dtype=torch.float32, output_loading_info=True,
    )
    if any(info.get(key) for key in ("missing_keys", "unexpected_keys", "mismatched_keys", "error_msgs")):
        raise ValueError("Model weights do not load exactly")
    extractor = Wav2Vec2FeatureExtractor.from_pretrained(MODEL, local_files_only=True)
    return model.to(device).eval().requires_grad_(False), extractor


def tensors(samples, padded_samples, processor):
    result = processor(list(samples), sampling_rate=16000, return_tensors="pt",
                       padding="max_length", max_length=padded_samples, truncation=False,
                       return_attention_mask=True)
    if (tuple(result.input_values.shape) != (len(samples), padded_samples)
            or not torch.isfinite(result.input_values).all()
            or result.attention_mask.sum(1).tolist() != [len(item) for item in samples]):
        raise ValueError("Preprocessing changed retained waveform length")
    return result


def forward(model, inputs, device):
    values = inputs.input_values.to(device)
    mask = inputs.attention_mask.to(device)
    with torch.inference_mode():
        result = model(input_values=values, attention_mask=mask, output_hidden_states=True)
        states = torch.stack([result.hidden_states[index] for index in LAYERS], dim=1)
        return states.cpu(), result.logits.cpu()


def probe(model, processor, device, clips):
    first = min(clips, key=lambda clip: clip.frames)
    second = min(clips, key=lambda clip: abs(clip.frames - 84))
    samples = [load_samples(clip) for clip in (first, second)]
    padded = (((max(clip.frames for clip in (first, second)) + 31) // 32) * 32 - 1) * 320 + 400
    # Convolution may have up to 319 trailing input samples that do not make a frame.
    padded = max(padded, max(map(len, samples)))
    stacked, logits = forward(model, tensors(samples, padded, processor), device)
    evidence = []
    for index, (clip, item) in enumerate(zip((first, second), samples, strict=True)):
        solo, solo_logits = forward(model, tensors([item], len(item), processor), device)
        feature_diff = (stacked[index, :, :clip.frames] - solo[0]).abs().max().item()
        logit_diff = (logits[index, :clip.frames] - solo_logits[0]).abs().max().item()
        if feature_diff > 0.002 or logit_diff > 0.002:
            raise ValueError(f"Padded/solo projection drift: {feature_diff:.6g}, {logit_diff:.6g}")
        evidence.append({"frames": clip.frames, "features_max_abs": feature_diff,
                         "logits_max_abs": logit_diff})
    return evidence


def extract(partition, output, device, view="clean", lock=None):
    if view != "clean" and view not in ((TRAIN_VIEW,) if partition == "train" else DEV_VIEWS):
        raise ValueError("Acoustic view does not match the partition")
    if partition == "dev":
        if lock is None:
            raise ValueError("Freeze all training and refit checkpoints before DEV extraction")
        verified_lock(lock)
    clips = load_split(partition)
    if partition == "dev":
        check_disjoint(load_split("train"), clips)
    output.mkdir(parents=True, exist_ok=False)
    model, processor = load_model(device)
    parity = probe(model, processor, device, clips)
    print(json.dumps({"probe": parity, "device": device}), flush=True)
    start = time.monotonic()
    frames = 0
    manifest = {}
    batches = make_batches(clips, max_rows=12, frame_budget=1024)
    for index, batch in enumerate(batches):
        samples = [load_samples(clip) for clip in batch.clips]
        if view != "clean":
            samples = [perturb(samples_row, clip.digest, view)
                       for samples_row, clip in zip(samples, batch.clips, strict=True)]
        # Keep all original samples even when their final stride is incomplete.
        padded = batch.samples + 319
        states, logits = forward(model, tensors(samples, padded, processor), device)
        if (tuple(states.shape) != (len(samples), len(LAYERS), batch.frames, HIDDEN_SIZE)
                or logits.shape != (len(samples), batch.frames, xlsr_timit.VOCAB_SIZE)
                or not torch.isfinite(states).all() or not torch.isfinite(logits).all()):
            raise ValueError("Unexpected XLS-R output shape or value")
        for row, clip in enumerate(batch.clips):
            ordinal = len(manifest)
            name = f"{ordinal:05}.npy"
            features = states[row, :, :clip.frames].to(torch.float16).contiguous().numpy()
            np.save(output / name, features, allow_pickle=False)
            record = {"feature": name, "waveform_sha256": clip.digest, "frames": clip.frames,
                      "feature_sha256": sha256(output / name)}
            if partition == "dev":
                frame_ids = logits[row, :clip.frames].argmax(-1).tolist()
                record["native_greedy"] = xlsr_timit.collapse_frames(frame_ids).phones
            manifest[clip.id] = record
            frames += clip.frames
        if index % 50 == 0 or index == len(batches) - 1:
            print(f"{partition}: batch {index + 1}/{len(batches)}, clips {len(manifest)}, "
                  f"seconds {time.monotonic() - start:.1f}", flush=True)
    write_json(output / "cache.json", {"partition": partition, "weights": WEIGHT_SHA256,
               "layers": LAYERS, "frames": frames, "device": device, "view": view, "padded_solo": parity,
               "seconds": time.monotonic() - start, "lock_sha256": sha256(lock) if lock else None,
               "entries": manifest})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("partition", choices=("train", "dev"))
    parser.add_argument("output", type=Path)
    parser.add_argument("--device", choices=("cpu", "mps"), default="mps")
    parser.add_argument("--view", choices=("clean", *VIEWS), default="clean")
    parser.add_argument("--lock", type=Path)
    args = parser.parse_args()
    torch.set_num_threads(4 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    extract(args.partition, args.output, args.device, args.view, args.lock)


if __name__ == "__main__":
    main()
