"""Compute frame log-posteriors for a split/view and save them (plus greedy phones).

    python -m cadence_model.infer MODEL SPLIT VIEW OUT.npz [--purpose text]

MODEL is a Cadence checkpoint directory, several joined by ',' (log-prob average),
or ``pasketti`` for the released 55-character model (greedy IPA only).
SPLIT is inner, dev, or a generic manifest path. Every DEV run is appended to
eval/dev-looks.jsonl so the number of DEV looks stays auditable.
"""
import argparse
import datetime
import json
from pathlib import Path

import numpy as np
import torch

from .augment import eval_view
from .jibo import load_audio, load_manifest
from .model import PASKETTI, frames_for, load_checkpoint, normalize, offline
from .phones import ID_TO_PHONE, ipa_to_phones

WORKSPACE = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model"
CACHE = WORKSPACE / "cache"
DEV_LOOKS = WORKSPACE / "eval/dev-looks.jsonl"


def device():
    return torch.device("mps" if torch.backends.mps.is_available() else "cpu")


def load_models(spec, dev=None):
    dev = dev or device()
    return [load_checkpoint(p, dev) for p in spec.split(",")]


@torch.no_grad()
def logprobs(models, samples, dev=None, max_seconds=60):
    """Average log-softmax over models. Returns list of (T, V) float32 arrays."""
    dev = dev or next(models[0].parameters()).device
    order = sorted(range(len(samples)), key=lambda i: len(samples[i]))
    result = [None] * len(samples)
    i = 0
    while i < len(order):
        j = i + 1
        while j < len(order) and len(samples[order[j]]) * (j - i + 1) <= max_seconds * 16000:
            j += 1
        idx = order[i:j]
        x, mask, lengths = normalize([samples[k] for k in idx], dev)
        acc = None
        for m in models:
            lp = m(x, attention_mask=mask).logits.float().log_softmax(-1)
            acc = lp.exp() if acc is None else acc + lp.exp()
        acc = (acc / len(models)).clamp_min(1e-12).log().cpu().numpy()
        for k, n, row in zip(idx, lengths, acc):
            result[k] = row[:frames_for(n)]
        i = j
    return result


def greedy_ids(lp):
    out, last = [], 0
    for t in lp.argmax(-1):
        t = int(t)
        if t and t != last:
            out.append(t)
        last = t
    return out


def split_data(split):
    if split in ("inner", "dev", "train_outer"):
        return load_manifest(CACHE / f"{split}.jsonl"), load_audio(CACHE / f"{split}-audio.npz")
    raise ValueError(split)


def pasketti_greedy(samples):
    from transformers import Wav2Vec2Processor, WavLMForCTC
    offline()
    proc = Wav2Vec2Processor.from_pretrained(PASKETTI, local_files_only=True)
    model = WavLMForCTC.from_pretrained(PASKETTI, local_files_only=True).to(device()).eval()
    vocab = {i: t for t, i in json.loads((PASKETTI / "vocab.json").read_text()).items()}
    lps = []
    with torch.no_grad():
        for s in samples:
            x, mask, n = normalize([s], device())
            lps.append(model(x, attention_mask=mask).logits[0].float().log_softmax(-1).cpu().numpy())
    texts = []
    for lp in lps:
        pieces, last = [], 0
        for t in lp.argmax(-1):
            t = int(t)
            if t and t != last:
                pieces.append(vocab[t])
            last = t
        texts.append("".join(pieces).replace("|", " ").strip())
    return texts, lps


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model")
    ap.add_argument("split")
    ap.add_argument("view")
    ap.add_argument("out", type=Path)
    ap.add_argument("--purpose", default="")
    args = ap.parse_args()
    rows, audio = split_data(args.split)
    samples = [eval_view(audio[r["id"]], r["id"], args.view) for r in rows]
    if args.split == "dev":
        DEV_LOOKS.parent.mkdir(parents=True, exist_ok=True)
        with DEV_LOOKS.open("a") as f:
            f.write(json.dumps({"time": datetime.datetime.now().isoformat(timespec="seconds"),
                                "model": args.model, "view": args.view, "purpose": args.purpose}) + "\n")
    args.out.parent.mkdir(parents=True, exist_ok=True)
    if args.model == "pasketti":
        texts, _ = pasketti_greedy(samples)
        hyps = {r["id"]: {"ipa": t, "phones": ipa_to_phones(t)[0], "unknown": ipa_to_phones(t)[1]}
                for r, t in zip(rows, texts)}
        args.out.with_suffix(".json").write_text(json.dumps(hyps, ensure_ascii=False))
        return
    models = load_models(args.model)
    lps = logprobs(models, samples)
    np.savez_compressed(args.out, **{r["id"].replace(":", "__"): lp.astype(np.float16)
                                     for r, lp in zip(rows, lps)})
    hyps = {r["id"]: {"phones": [ID_TO_PHONE[i] for i in greedy_ids(lp)]} for r, lp in zip(rows, lps)}
    args.out.with_suffix(".json").write_text(json.dumps(hyps))


if __name__ == "__main__":
    main()
