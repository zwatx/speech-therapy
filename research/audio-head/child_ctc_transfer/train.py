"""Fit fixed XLS-R feature heads using manual TRAIN productions only."""
import argparse
import json
from pathlib import Path
import time

import numpy as np
import torch
from safetensors.torch import load_file, save_file
from safetensors import safe_open
from torch import nn
from torch.nn import functional as F

from mdd_v1 import xlsr_timit
from mdd_v1.inventory import ID_TO_PHONE, PHONE_TO_ID
from .data import (MODEL, SEEDS, WEIGHT_SHA256, inner_children, load_split, make_batches,
                   sha256, write_json)

from .perturb import TRAIN_VIEW, alternate
from .ranking import RANKING, ranked_ctc

ARMS = ("linear", "multilayer", "temporal")
EPOCHS = 18
WIDTH = 160
LAYERS = 3
DIM = 1024
VOCAB = len(PHONE_TO_ID) + 1


def source_head():
    with safe_open(MODEL / "model.safetensors", framework="pt", device="cpu") as source:
        weight = source.get_tensor("lm_head.weight")
        bias = source.get_tensor("lm_head.bias")
    if weight.shape != (xlsr_timit.VOCAB_SIZE, DIM) or bias.shape != (xlsr_timit.VOCAB_SIZE,):
        raise ValueError("Unexpected native CTC head")
    output_weight = torch.zeros(VOCAB, DIM)
    output_bias = torch.full((VOCAB,), -8.)
    for native_id, token in enumerate(xlsr_timit.NATIVE_TOKENS):
        if native_id == xlsr_timit.BLANK_ID:
            phone_id = 0
        elif token in xlsr_timit.PHONE_BY_TOKEN:
            phone_id = PHONE_TO_ID[xlsr_timit.PHONE_BY_TOKEN[token]]
        else:
            continue
        output_weight[phone_id] = weight[native_id]
        output_bias[phone_id] = bias[native_id]
    return output_weight, output_bias


class TemporalBlock(nn.Module):
    def __init__(self, dilation):
        super().__init__()
        self.norm = nn.LayerNorm(WIDTH)
        self.filter = nn.Conv1d(WIDTH, WIDTH, 5, padding=2 * dilation, dilation=dilation)
        self.dropout = nn.Dropout(.1)

    def forward(self, values, mask):
        context = self.norm(values).masked_fill(~mask, 0).transpose(1, 2)
        context = self.filter(context).transpose(1, 2)
        return values + self.dropout(F.gelu(context))


class Head(nn.Module):
    def __init__(self, arm):
        super().__init__()
        if arm not in ARMS:
            raise ValueError(f"Unknown transfer arm {arm}")
        self.base = nn.Linear(DIM, VOCAB)
        self.residual = arm != "linear"
        if self.residual:
            self.project = nn.Linear(LAYERS * DIM, WIDTH)
            self.dropout = nn.Dropout(.1)
            self.blocks = nn.ModuleList(
                [TemporalBlock(dilation) for dilation in (1, 2, 4)] if arm == "temporal" else []
            )
            self.output = nn.Linear(WIDTH, VOCAB)
            nn.init.zeros_(self.output.weight)
            nn.init.zeros_(self.output.bias)

    def forward(self, frames, lengths):
        logits = self.base(frames[:, -1])
        if self.residual:
            mask = torch.arange(frames.shape[2], device=frames.device)[None, :, None] < lengths[:, None, None]
            features = F.layer_norm(frames, (DIM,)).transpose(1, 2).flatten(-2)
            hidden = self.dropout(F.gelu(self.project(features)))
            for block in self.blocks:
                hidden = block(hidden, mask)
            logits = logits + self.output(hidden.masked_fill(~mask, 0))
        return logits


def cache_rows(directory, partition, clips, view="clean"):
    cache = json.loads((directory / "cache.json").read_text())
    if (cache["partition"] != partition or cache["weights"] != WEIGHT_SHA256
            or cache["layers"] != [12, 20, 24] or cache.get("view", "clean") != view):
        raise ValueError("Cache does not match the fixed encoder/partition")
    entries = cache["entries"]
    if entries.keys() != {clip.id for clip in clips}:
        raise ValueError("Cache does not have exact split coverage")
    frames = {}
    for clip in clips:
        entry = entries[clip.id]
        path = directory / entry["feature"]
        if (entry["frames"] != clip.frames or entry["waveform_sha256"] != clip.digest
                or path.parent != directory or sha256(path) != entry["feature_sha256"]):
            raise ValueError("Cache binding failure")
        item = np.load(path, allow_pickle=False)
        if (item.dtype != np.float16 or item.shape != (LAYERS, clip.frames, DIM)
                or not np.isfinite(item).all()):
            raise ValueError("Invalid cached feature tensor")
        frames[clip.id] = item
    return frames


def batch_tensors(batch, frames, device):
    values = np.zeros((len(batch.clips), LAYERS, batch.frames, DIM), dtype=np.float16)
    for index, clip in enumerate(batch.clips):
        values[index, :, :clip.frames] = frames[clip.id]
    lengths = torch.tensor([clip.frames for clip in batch.clips], dtype=torch.long)
    return torch.from_numpy(values).to(device=device, dtype=torch.float32), lengths


def ctc_targets(batch):
    target_ids = []
    for clip in batch.clips:
        target = clip.targets
        minimum_frames = len(target) + sum(a == b for a, b in zip(target, target[1:]))
        if minimum_frames > clip.frames:
            raise ValueError("CTC target exceeds available frames")
        target_ids.extend(target)
    return torch.tensor(target_ids), torch.tensor([len(clip.phones) for clip in batch.clips])


def collapse(ids):
    previous = 0
    result = []
    for value in ids:
        if value != 0 and value != previous:
            result.append(ID_TO_PHONE[value])
        previous = value
    return result


def distance(a, b):
    previous = list(range(len(b) + 1))
    for index, left in enumerate(a, start=1):
        current = [index]
        for offset, right in enumerate(b, start=1):
            current.append(min(previous[offset] + 1, current[-1] + 1,
                               previous[offset - 1] + (left != right)))
        previous = current
    return previous[-1]


def predict(models, clips, frames, device):
    for model in models:
        model.eval()
    predictions = {}
    replicates = [{} for _ in models]
    with torch.inference_mode():
        for batch in make_batches(clips, max_rows=24, frame_budget=2048):
            values, lengths = batch_tensors(batch, frames, device)
            probabilities = torch.stack(
                [model(values, lengths.to(device)).cpu().softmax(-1) for model in models]
            )
            if not torch.isfinite(probabilities).all():
                raise ValueError("Nonfinite recognition probabilities")
            decoded = probabilities.argmax(dim=-1)
            average = probabilities.mean(dim=0).argmax(dim=-1)
            for index, clip in enumerate(batch.clips):
                predictions[clip.id] = collapse(average[index, :clip.frames].tolist())
                for replicate, ids in zip(replicates, decoded, strict=True):
                    replicate[clip.id] = collapse(ids[index, :clip.frames].tolist())
    return predictions, replicates


def save_weights(model, path):
    state = {name: tensor.detach().cpu().contiguous() for name, tensor in model.state_dict().items()}
    save_file(state, path)


def load_weights(arm, path, device):
    model = Head(arm)
    model.load_state_dict(load_file(path, device="cpu"), strict=True)
    return model.to(device).eval()


def make_model(arm, seed, initial, device):
    torch.manual_seed(seed)
    model = Head(arm)
    with torch.no_grad():
        model.base.weight.copy_(initial[0])
        model.base.bias.copy_(initial[1])
    model = model.to(device)
    parameters = [{"params": model.base.parameters(), "lr": .0005}]
    if model.residual:
        other = [p for name, p in model.named_parameters() if not name.startswith("base.")]
        parameters.append({"params": other, "lr": .0015})
    return model, torch.optim.AdamW(parameters, weight_decay=.01, foreach=False)


def train_epoch(model, optimizer, clips, frames, device, seed, rank_deletions=False):
    model.train()
    total = torch.zeros(())
    batches = make_batches(clips, max_rows=24, frame_budget=2048, seed=seed)
    for batch in batches:
        inputs, lengths = batch_tensors(batch, frames, device)
        targets, target_lengths = ctc_targets(batch)
        optimizer.zero_grad(set_to_none=True)
        # The CTC kernel is CPU-only on this MPS/PyTorch build. The copy back
        # to CPU preserves autograd through the sequence head and convolutions.
        logits = model(inputs, lengths.to(device)).cpu()
        log_probs = logits.log_softmax(-1).transpose(0, 1)
        if rank_deletions:
            loss = ranked_ctc(log_probs, targets, lengths, target_lengths, batch, seed)
        else:
            loss = F.ctc_loss(log_probs, targets, lengths, target_lengths, blank=0)
        if not torch.isfinite(loss):
            raise ValueError("Nonfinite training loss")
        loss.backward()
        nn.utils.clip_grad_norm_(model.parameters(), 1., error_if_nonfinite=True, foreach=False)
        optimizer.step()
        total += loss.detach() * len(batch.clips)
    return total.item() / len(clips)


def fit(arm, seed, clips, frames, initial, output, device, augmented=None, rank_deletions=False):
    output.mkdir(exist_ok=False)
    held = inner_children(clips)
    inner = [clip for clip in clips if clip.child in held]
    fit_rows = [clip for clip in clips if clip.child not in held]
    start = time.monotonic()
    model, optimizer = make_model(arm, seed, initial, device)
    best = None
    history = []
    references = sum(len(clip.phones) for clip in inner)
    for epoch in range(1, EPOCHS + 1):
        batch_frames = alternate(frames, augmented, fit_rows, epoch)
        loss = train_epoch(model, optimizer, fit_rows, batch_frames, device, 1000 * seed + epoch, rank_deletions)
        predictions, _ = predict([model], inner, frames, device)
        edits = sum(distance(clip.phones, predictions[clip.id]) for clip in inner)
        result = {"phase": "select", "epoch": epoch, "loss": loss, "edits": edits,
                  "phone_error_rate": edits / references, "seconds": time.monotonic() - start}
        history.append(result)
        print(json.dumps(dict(arm=arm, seed=seed, **result)), flush=True)
        if best is None or edits < best["edits"]:
            best = result
            save_weights(model, output / "inner-best.safetensors")
        write_json(output / "history.json", history)
    del model, optimizer
    model, optimizer = make_model(arm, seed, initial, device)
    for epoch in range(1, best["epoch"] + 1):
        batch_frames = alternate(frames, augmented, clips, epoch)
        loss = train_epoch(model, optimizer, clips, batch_frames, device, 1000 * seed + epoch, rank_deletions)
        result = {"phase": "refit", "epoch": epoch, "loss": loss, "seconds": time.monotonic() - start}
        history.append(result)
        print(json.dumps(dict(arm=arm, seed=seed, **result)), flush=True)
        write_json(output / "history.json", history)
    final = output / "refit.safetensors"
    save_weights(model, final)
    write_json(output / "complete.json", {"arm": arm, "seed": seed, "device": device,
               "checkpoint_sha256": sha256(final), "selection": best, "inner_clips": len(inner),
               "fitting_clips": len(fit_rows), "inner_reference_phones": references,
               "inner_children": sorted(held), "train_clips": len(clips),
               "train_views": ["clean", TRAIN_VIEW] if augmented is not None else ["clean"],
               "objective": RANKING if rank_deletions else "ctc"})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--arms", nargs="+", choices=ARMS, default=ARMS)
    parser.add_argument("--seeds", nargs="+", type=int, choices=SEEDS, default=SEEDS)
    parser.add_argument("--device", choices=("cpu", "mps"), default="mps")
    parser.add_argument("--augmented-cache", type=Path)
    parser.add_argument("--rank-deletions", action="store_true")
    args = parser.parse_args()
    torch.set_num_threads(6 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    args.output.mkdir(parents=True, exist_ok=True)
    clips = load_split("train")
    if sha256(MODEL / "model.safetensors") != WEIGHT_SHA256:
        raise ValueError("XLS-R starting weights differ from the frozen revision")
    initial = source_head()
    frames = cache_rows(args.cache, "train", clips)
    if args.augmented_cache and list(args.arms) != ["temporal"]:
        raise ValueError("Augmentation is declared only for the temporal architecture")
    augmented = (cache_rows(args.augmented_cache, "train", clips, TRAIN_VIEW)
                 if args.augmented_cache else None)
    if args.rank_deletions and (list(args.arms) != ["temporal"] or augmented):
        raise ValueError("Deletion ranking is declared only for clean temporal fitting")
    for arm in args.arms:
        for seed in args.seeds:
            fit(arm, seed, clips, frames, initial, args.output / f"{arm}-{seed}", args.device, augmented, args.rank_deletions)


if __name__ == "__main__":
    main()
