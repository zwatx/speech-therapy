"""Fine-tune a standalone copy of the last four XLS-R blocks on JIBO TRAIN."""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import time

import torch
from safetensors import safe_open
from safetensors.torch import load_file
from torch import nn
from torch.nn import functional as F
from transformers import Wav2Vec2Config
from transformers.models.wav2vec2.modeling_wav2vec2 import Wav2Vec2EncoderLayerStableLayerNorm

from mdd_v1 import xlsr_timit
from mdd_v1.inventory import PHONE_TO_ID
from .data import (MODEL, SEEDS, WEIGHT_SHA256, inner_children, load_samples, load_split,
                   make_batches, sha256, write_json)
from .features import LAYERS, load_model, tensors
from .train import (VOCAB, batch_tensors, cache_rows, ctc_targets, distance, predict,
                    save_weights, source_head)

ARM = "upper"
FIRST_BLOCK = 20
FINAL_LAYER = 24
UPPER_INDEX = LAYERS.index(FIRST_BLOCK)
FINAL_INDEX = LAYERS.index(FINAL_LAYER)
CONFIG_SHA256 = "17158b6f99c0bef454c7313b021240c7133a4039f229c28d4495ecd207f9f007"
EPOCHS = 6
MAX_ROWS = 24
FRAME_BUDGET = 2048
BLOCK_LR = .00002
HEAD_LR = .0005
WEIGHT_DECAY = .01
CLIP_NORM = 1.


class UpperCTC(nn.Module):
    def __init__(self, config):
        super().__init__()
        if not config.do_stable_layer_norm or config._attn_implementation != "eager":
            raise ValueError("Upper transfer requires stable layer norm and eager attention")
        self.blocks = nn.ModuleList(
            Wav2Vec2EncoderLayerStableLayerNorm(config)
            for _ in range(FIRST_BLOCK, FINAL_LAYER)
        )
        self.norm = nn.LayerNorm(config.hidden_size, eps=config.layer_norm_eps)
        self.base = nn.Linear(config.hidden_size, VOCAB)

    def encode(self, hidden, lengths):
        valid = torch.arange(hidden.shape[1], device=hidden.device)[None, :] < lengths[:, None]
        hidden = hidden.masked_fill(~valid[..., None], 0)
        # Eager attention uses an additive key mask, broadcast across queries and heads.
        key_mask = (~valid[:, None, None, :]).to(hidden.dtype) * torch.finfo(hidden.dtype).min
        for block in self.blocks:
            hidden = block(hidden, attention_mask=key_mask)[0]
        return self.norm(hidden).masked_fill(~valid[..., None], 0)

    def forward(self, frames, lengths):
        hidden = self.encode(frames[:, UPPER_INDEX], lengths)
        return self.base(hidden)


def source_config():
    path = MODEL / "config.json"
    if sha256(path) != CONFIG_SHA256:
        raise ValueError("XLS-R config differs from the pinned config")
    config = Wav2Vec2Config.from_dict(json.loads(path.read_text()))
    config._attn_implementation = "eager"
    return config


def source_upper():
    path = MODEL / "model.safetensors"
    if sha256(path) != WEIGHT_SHA256:
        raise ValueError("XLS-R starting weights differ from the frozen revision")
    model = UpperCTC(source_config())
    encoder = "wav2vec2.encoder."
    prefixes = {
        f"blocks.{index}.": f"{encoder}layers.{index + FIRST_BLOCK}."
        for index in range(FINAL_LAYER - FIRST_BLOCK)
    }
    prefixes["norm."] = encoder + "layer_norm."
    with safe_open(path, framework="pt", device="cpu") as source:
        state = {
            target + key.removeprefix(origin): source.get_tensor(key)
            for target, origin in prefixes.items()
            for key in source.keys()
            if key.startswith(origin)
        }
    state["base.weight"], state["base.bias"] = source_head()
    model.load_state_dict(state, strict=True)
    return model


def make_model(initial, seed, device):
    torch.manual_seed(seed)
    model = deepcopy(initial).to(device)
    optimizer = torch.optim.AdamW([
        {"params": list(model.blocks.parameters()) + list(model.norm.parameters()), "lr": BLOCK_LR},
        {"params": model.base.parameters(), "lr": HEAD_LR},
    ], weight_decay=WEIGHT_DECAY, foreach=False)
    return model, optimizer


def update(model, optimizer, batch, frames, device):
    values, lengths = batch_tensors(batch, frames, device)
    targets, target_lengths = ctc_targets(batch)
    optimizer.zero_grad(set_to_none=True)
    # Autograd follows the device copy back into the MPS encoder blocks.
    logits = model(values, lengths.to(device)).cpu()
    loss = F.ctc_loss(logits.log_softmax(-1).transpose(0, 1), targets,
                      lengths, target_lengths, blank=0, reduction="mean", zero_infinity=False)
    if not torch.isfinite(loss):
        raise ValueError("Nonfinite upper-block training loss")
    loss.backward()
    grad_norm = nn.utils.clip_grad_norm_(model.parameters(), CLIP_NORM,
                                        error_if_nonfinite=True, foreach=False)
    optimizer.step()
    return loss.item(), grad_norm


def batches(clips, seed=None):
    return make_batches(clips, max_rows=MAX_ROWS, frame_budget=FRAME_BUDGET, seed=seed)


def train_epoch(model, optimizer, clips, frames, device, seed):
    model.train()
    total = 0.
    for batch in batches(clips, seed):
        loss, _ = update(model, optimizer, batch, frames, device)
        total += loss * len(batch.clips)
    return total / len(clips)


def fit(seed, clips, frames, initial, output, device):
    output.mkdir(exist_ok=False)
    held = inner_children(clips)
    inner = [clip for clip in clips if clip.child in held]
    fit_rows = [clip for clip in clips if clip.child not in held]
    references = sum(len(clip.phones) for clip in inner)
    start = time.monotonic()
    model, optimizer = make_model(initial, seed, device)
    best = None
    history = []
    for epoch in range(1, EPOCHS + 1):
        loss = train_epoch(model, optimizer, fit_rows, frames, device, 1000 * seed + epoch)
        predictions, _ = predict([model], inner, frames, device)
        edits = sum(distance(clip.phones, predictions[clip.id]) for clip in inner)
        result = {"phase": "select", "epoch": epoch, "loss": loss, "edits": edits,
                  "phone_error_rate": edits / references, "seconds": time.monotonic() - start}
        history.append(result)
        print(json.dumps(dict(arm=ARM, seed=seed, **result)), flush=True)
        if best is None or edits < best["edits"]:
            best = result
            save_weights(model, output / "inner-best.safetensors")
        write_json(output / "history.json", history)

    del model, optimizer
    model, optimizer = make_model(initial, seed, device)
    for epoch in range(1, best["epoch"] + 1):
        loss = train_epoch(model, optimizer, clips, frames, device, 1000 * seed + epoch)
        result = {"phase": "refit", "epoch": epoch, "loss": loss, "seconds": time.monotonic() - start}
        history.append(result)
        print(json.dumps(dict(arm=ARM, seed=seed, **result)), flush=True)
        write_json(output / "history.json", history)
    final = output / "refit.safetensors"
    save_weights(model, final)
    write_json(output / "complete.json", {"arm": ARM, "seed": seed, "device": device,
               "checkpoint_sha256": sha256(final), "selection": best, "inner_clips": len(inner),
               "fitting_clips": len(fit_rows), "inner_reference_phones": references,
               "inner_children": sorted(held), "train_clips": len(clips)})


def load_weights(path, device):
    """Load an upper checkpoint after the shared evaluator verifies its hash."""
    model = UpperCTC(source_config())
    model.load_state_dict(load_file(path, device="cpu"), strict=True)
    return model.to(device).eval()


def max_error(actual, expected, tolerance):
    torch.testing.assert_close(actual, expected, rtol=0, atol=tolerance)
    return (actual - expected).abs().max().item()


@torch.inference_mode()
def transfer_parity(initial, clips, frames):
    model = initial.eval()
    teacher, processor = load_model("cpu")
    encoder = teacher.wav2vec2.encoder
    observed = {}

    def before_block(_module, args):
        observed["pre20"] = args[0]

    def after_norm(_module, _args, result):
        observed["final"] = result

    sample_clips = (min(clips, key=lambda clip: clip.frames),
                    min(clips, key=lambda clip: abs(clip.frames - 84)))
    waveforms = [load_samples(clip) for clip in sample_clips]
    inputs = tensors(waveforms, max(map(len, waveforms)), processor)
    with encoder.layers[FIRST_BLOCK].register_forward_pre_hook(before_block):
        with encoder.layer_norm.register_forward_hook(after_norm):
            result = teacher(**inputs, output_hidden_states=True)
    torch.testing.assert_close(result.hidden_states[FIRST_BLOCK], observed["pre20"], rtol=0, atol=0)
    torch.testing.assert_close(result.hidden_states[FINAL_LAYER], observed["final"], rtol=0, atol=0)

    lengths = torch.tensor([clip.frames for clip in sample_clips])
    sliced = model.encode(result.hidden_states[FIRST_BLOCK], lengths)
    mapped = {xlsr_timit.BLANK_ID: 0}
    mapped.update({native: PHONE_TO_ID[xlsr_timit.PHONE_BY_TOKEN[token]]
                   for native, token in enumerate(xlsr_timit.NATIVE_TOKENS)
                   if token in xlsr_timit.PHONE_BY_TOKEN})
    logits = model.base(sliced)[:, :, list(mapped.values())]
    evidence = []
    for row, clip in enumerate(sample_clips):
        length = clip.frames
        layer20 = result.hidden_states[FIRST_BLOCK][row:row + 1, :length]
        solo = model.encode(layer20, lengths[row:row + 1])[0]
        cached = torch.from_numpy(frames[clip.id]).float()
        replay = model.encode(cached[UPPER_INDEX].unsqueeze(0), lengths[row:row + 1])[0]
        evidence.append({
            "frames": length,
            "float32_hidden_max_abs": max_error(sliced[row, :length], observed["final"][row, :length], .002),
            "float32_mapped_logit_max_abs": max_error(logits[row, :length],
                                                     result.logits[row, :length, list(mapped)], .002),
            "padded_solo_hidden_max_abs": max_error(sliced[row, :length], solo, .002),
            "padded_solo_logit_max_abs": max_error(model.base(sliced[row, :length]), model.base(solo), .002),
            "cache_hidden_max_abs": max_error(replay, cached[FINAL_INDEX], .03),
            "cache_logit_max_abs": max_error(model.base(replay), model.base(cached[FINAL_INDEX]), .03),
        })
    return evidence


def probe(initial, clips, frames, device):
    parity = transfer_parity(initial, clips, frames)
    seed = SEEDS[0]
    held = inner_children(clips)
    fit_rows = [clip for clip in clips if clip.child not in held]
    fit_batches = batches(fit_rows, 1000 * seed + 1)
    batch = next(batch for batch in fit_batches if batch.frames == 64 and len(batch.clips) == 24)
    model, optimizer = make_model(initial, seed, device)
    model.train()
    # Read representative weights on CPU outside the timed device update.
    params = {f"block_{index}": block.attention.q_proj.weight
              for index, block in enumerate(model.blocks, FIRST_BLOCK)}
    params.update(norm=model.norm.weight, head=model.base.weight)
    before = {name: param.detach().flatten()[:16].cpu().clone() for name, param in params.items()}
    if device == "mps":
        torch.mps.synchronize()
    start = time.monotonic()
    loss, grad_norm = update(model, optimizer, batch, frames, device)
    if device == "mps":
        torch.mps.synchronize()
    seconds = time.monotonic() - start
    changes = {
        name: (param.detach().flatten()[:16].cpu() - before[name]).abs().max().item()
        for name, param in params.items()
    }
    if not all(delta > 0 for delta in changes.values()):
        raise ValueError("The smoke update did not reach all upper blocks, norm and head")
    return {"parity": parity, "smoke": {"device": device, "seconds": seconds, "loss": loss,
            "unclipped_gradient_norm": grad_norm.item(), "weight_deltas": changes,
            "batch_clips": len(batch.clips), "padded_frames_per_clip": batch.frames,
            "valid_frames": sum(clip.frames for clip in batch.clips),
            "inner_fit_batches": len(fit_batches), "full_train_batches": len(batches(clips))}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("fit", "probe"))
    parser.add_argument("cache", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--device", choices=("cpu", "mps"), default="mps")
    args = parser.parse_args()
    torch.set_num_threads(4 if args.device == "cpu" else 2)
    torch.set_num_interop_threads(1)
    if args.output.exists():
        raise FileExistsError(args.output)
    clips = load_split("train")
    for batch in batches(clips):
        ctc_targets(batch)
    initial = source_upper()
    frames = cache_rows(args.cache, "train", clips)
    if args.command == "probe":
        evidence = probe(initial, clips, frames, args.device)
        write_json(args.output, evidence)
        print(json.dumps(evidence), flush=True)
        return
    args.output.mkdir(parents=True, exist_ok=False)
    write_json(args.output / "config.json", {
        "arm": ARM, "weights": WEIGHT_SHA256, "teacher_config": CONFIG_SHA256,
        "train_cache_sha256": sha256(args.cache / "cache.json"),
        "train_layers": [FIRST_BLOCK], "cache_dtype": "float16", "fit_dtype": "float32",
        "epochs": EPOCHS, "seeds": SEEDS, "max_rows": MAX_ROWS, "frame_budget": FRAME_BUDGET,
        "block_lr": BLOCK_LR, "head_lr": HEAD_LR, "weight_decay": WEIGHT_DECAY,
        "grad_clip": CLIP_NORM, "device": args.device, "torch": torch.__version__,
    })
    for seed in SEEDS:
        fit(seed, clips, frames, initial, args.output / f"{ARM}-{seed}", args.device)


if __name__ == "__main__":
    main()
