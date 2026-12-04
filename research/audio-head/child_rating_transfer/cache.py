"""Extract and bind frozen XLS-R frames from official SpeechOcean TRAIN only."""
import argparse
import json
from pathlib import Path
import time

import numpy as np
import torch

from child_ctc_transfer.data import WEIGHT_SHA256, make_batches, sha256, write_json
from child_ctc_transfer.features import HIDDEN_SIZE, LAYERS, forward, load_model, tensors

from .data import OUTPUT, load_cohort, read_samples, roster_binding


def cache_frames(root, clips, rows):
    root.mkdir(mode=0o700, exist_ok=False)
    torch.set_num_threads(6)
    torch.set_num_interop_threads(1)
    model, processor = load_model("cpu")
    clips_for_probe = (min(clips, key=lambda x: x.frames), min(clips, key=lambda x: abs(x.frames - 148)))
    samples = [read_samples(clip) for clip in clips_for_probe]
    states, logits = forward(model, tensors(samples, max(map(len, samples)), processor), "cpu")
    probe = []
    for i, (clip, sample) in enumerate(zip(clips_for_probe, samples, strict=True)):
        solo, solo_logits = forward(model, tensors([sample], len(sample), processor), "cpu")
        source_error = (logits[i, :clip.frames] - solo_logits[0]).abs().max().item()
        hidden_error = (states[i, :, :clip.frames] - solo[0]).abs().max().item()
        if max(source_error, hidden_error) > .002:
            raise ValueError("Padded versus unpadded encoder inference differs")
        probe.append({"frames": clip.frames, "logits_max_abs": source_error, "hidden_max_abs": hidden_error})
    start = time.monotonic()
    entries = {}
    batches = make_batches(clips, max_rows=12, frame_budget=1024)
    for index, batch in enumerate(batches, start=1):
        samples = [read_samples(clip) for clip in batch.clips]
        padded = (batch.frames - 1) * 320 + 719
        states, _ = forward(model, tensors(samples, padded, processor), "cpu")
        if states.shape != (len(samples), len(LAYERS), batch.frames, HIDDEN_SIZE):
            raise ValueError("Unexpected XLS-R hidden state shape")
        for clip, frames in zip(batch.clips, states, strict=True):
            matrix = frames[:, :clip.frames].to(torch.float16).contiguous().numpy()
            if not np.isfinite(matrix).all():
                raise ValueError("Nonfinite XLS-R hidden states")
            path = root / (clip.id + ".npy")
            np.save(path, matrix, allow_pickle=False)
            entries[clip.id] = {"clip": clip.binding, "sha256": sha256(path)}
        if index % 10 == 0 or index == 1 or index == len(batches):
            print(f"XLS-R batches {index}/{len(batches)}, clips {len(entries)}, {time.monotonic() - start:.1f}s",
                  flush=True)
    write_json(root / "cache.json", {"partition": "speechocean-official-train-ages-6-12",
               "weights": WEIGHT_SHA256, "layers": LAYERS, "entries": entries, "probe": probe,
               "roster_sha256": roster_binding(clips, rows), "torch": str(torch.__version__),
               "seconds": time.monotonic() - start})


def read_cache(root, clips, rows):
    manifest = json.loads((root / "cache.json").read_text())
    if (manifest["partition"] != "speechocean-official-train-ages-6-12" or manifest["weights"] != WEIGHT_SHA256
            or manifest["layers"] != list(LAYERS) or manifest["roster_sha256"] != roster_binding(clips, rows)
            or manifest["entries"].keys() != {clip.id for clip in clips}):
        raise ValueError("Frame cache population, source, or vote binding differs")
    for clip in clips:
        entry = manifest["entries"][clip.id]
        path = root / (clip.id + ".npy")
        if entry["clip"] != clip.binding or sha256(path) != entry["sha256"]:
            raise ValueError("Frame cache waveform, occurrence, or file binding differs")
        frames = np.load(path, allow_pickle=False)
        if (frames.shape != (len(LAYERS), clip.frames, HIDDEN_SIZE)
                or frames.dtype != np.float16 or not np.isfinite(frames).all()):
            raise ValueError("Frame matrix shape or values differ")
        yield clip, frames


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, default=OUTPUT / "frames")
    args = parser.parse_args()
    clips, rows = load_cohort()
    print(f"Admitted {len(clips)} TRAIN clips and {len(rows)} occurrences", flush=True)
    cache_frames(args.output, clips, rows)
