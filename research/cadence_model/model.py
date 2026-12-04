"""Pasketti WavLM-large with a broad ARPAbet(+DX) CTC head."""
import json
import os
from pathlib import Path

import torch
from torch import nn
from transformers import WavLMForCTC, WavLMConfig

from .phones import TOKENS, PASKETTI_SEED

REPO = Path(__file__).resolve().parents[2]
PASKETTI = REPO / "work/model-improvement-20261201/pasketti/model"


def offline():
    os.environ.setdefault("HF_HUB_OFFLINE", "1")
    os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")


def from_pasketti(spec_time=0.05, spec_feature=0.0, layerdrop=0.1, dropout=0.1, inter_layer=None):
    """Load released Pasketti and replace its 55-char head with a 41-token head.

    Each new phone row is initialised from the Pasketti row of its primary IPA
    character so training starts close to the released recogniser.
    """
    offline()
    model = WavLMForCTC.from_pretrained(PASKETTI, local_files_only=True, dtype=torch.float32)
    vocab = json.loads((PASKETTI / "vocab.json").read_text())
    old = model.lm_head
    head = nn.Linear(old.in_features, len(TOKENS))
    with torch.no_grad():
        head.weight[0] = old.weight[vocab["<blank>"]]
        head.bias[0] = old.bias[vocab["<blank>"]]
        for i, token in enumerate(TOKENS[1:], 1):
            src = vocab[PASKETTI_SEED[token]]
            head.weight[i] = old.weight[src]
            head.bias[i] = old.bias[src]
    model.lm_head = head
    configure(model, spec_time, spec_feature, layerdrop, dropout)
    if inter_layer:
        model.inter_head = nn.Linear(old.in_features, len(TOKENS))
        with torch.no_grad():
            model.inter_head.weight.copy_(head.weight)
            model.inter_head.bias.copy_(head.bias)
        model.config.inter_layer = inter_layer
    return model


def configure(model, spec_time, spec_feature, layerdrop, dropout):
    c = model.config
    c.vocab_size = len(TOKENS)
    c.pad_token_id = 0
    c.apply_spec_augment = spec_time > 0 or spec_feature > 0
    c.mask_time_prob = spec_time
    c.mask_time_length = 10
    c.mask_time_min_masks = 2 if spec_time > 0 else 0
    c.mask_feature_prob = spec_feature
    c.mask_feature_length = 12
    c.layerdrop = layerdrop
    c.hidden_dropout = dropout
    c.attention_dropout = dropout
    c.final_dropout = dropout
    c.ctc_zero_infinity = True
    model.wavlm.config = c
    if c.apply_spec_augment and getattr(model.wavlm, "masked_spec_embed", None) is None:
        raise ValueError("SpecAugment requires masked_spec_embed")


def load_checkpoint(path, device="cpu", dtype=torch.float32):
    """Load a fine-tuned Cadence checkpoint directory (config.json + model.pt)."""
    offline()
    path = Path(path)
    config = WavLMConfig.from_pretrained(path, local_files_only=True)
    config.vocab_size = len(TOKENS)
    config.apply_spec_augment = False
    config.layerdrop = 0.0
    model = WavLMForCTC(config)
    state = torch.load(path / "model.pt", map_location="cpu", weights_only=True)
    state = {k: v for k, v in state.items() if not k.startswith("inter_head")}
    missing, unexpected = model.load_state_dict(state, strict=False)
    missing = [m for m in missing if "masked_spec_embed" not in m]
    if missing or unexpected:
        raise ValueError(f"checkpoint mismatch missing={missing} unexpected={unexpected}")
    return model.to(device=device, dtype=dtype).eval().requires_grad_(False)


def save_checkpoint(model, path, extra=None):
    path = Path(path)
    path.mkdir(parents=True, exist_ok=True)
    model.config.save_pretrained(path)
    torch.save({k: v.detach().cpu() for k, v in model.state_dict().items()}, path / "model.pt")
    if extra:
        (path / "meta.json").write_text(json.dumps(extra, indent=2) + "\n")


def normalize(batch_samples, device, bucket=0, width=None, rows=None):
    """Zero-mean unit-variance per clip, padded; matches the Pasketti feature extractor.

    ``bucket`` rounds the padded width up (limits distinct MPS graph/allocation shapes).
    """
    lengths = [len(s) for s in batch_samples]
    fixed = width
    width = max(lengths) if fixed is None else max(fixed, max(lengths))
    if bucket and fixed is None:
        width = -(-width // bucket) * bucket
    n_rows = max(rows or 0, len(batch_samples))
    x = torch.zeros(n_rows, width)
    mask = torch.zeros(n_rows, width, dtype=torch.long)
    mask[len(batch_samples):, :400] = 1  # dummy rows keep a valid attention mask
    for i, s in enumerate(batch_samples):
        t = torch.as_tensor(s, dtype=torch.float32)
        t = (t - t.mean()) / torch.sqrt(t.var(unbiased=False) + 1e-7)
        x[i, :len(s)] = t
        mask[i, :len(s)] = 1
    return x.to(device), mask.to(device), lengths


def frames_for(samples):
    return (samples - 400) // 320 + 1


def student_from(path, spec_time=0.05, layerdrop=0.05, dropout=0.1):
    """WavLM (e.g. base+) SSL weights with a fresh 41-token CTC head."""
    offline()
    model = WavLMForCTC.from_pretrained(path, local_files_only=True, vocab_size=len(TOKENS),
                                        dtype=torch.float32, ignore_mismatched_sizes=True)
    configure(model, spec_time, 0.0, layerdrop, dropout)
    return model
