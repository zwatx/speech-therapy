"""Full fine-tuning of Pasketti on JIBO TRAIN-outer (+ optional extra manifests).

Model selection uses greedy PER on the 12 TRAIN-inner children. DEV is never read here.

    python -m cadence_model.train RUN_DIR --epochs 12 --lr 3e-5 ...

Extra manifests (``--extra path.jsonl``) are JSONL rows with ``audio`` (wav path),
``start``/``end`` seconds (optional), ``phones`` (ARPAbet, stress allowed) or ``ipa``,
and ``speaker``. They are appended to the training set only.
"""
import argparse
import json
import math
from pathlib import Path
import queue
import random
import threading
import time

import numpy as np
from scipy.io import wavfile
from scipy.signal import resample_poly
import torch
import torch.nn.functional as F

from .augment import Augmenter
from .decode import per
from .jibo import load_audio, load_manifest
from .model import from_pasketti, normalize, save_checkpoint, frames_for
from .phones import PHONE_TO_ID, ID_TO_PHONE, ipa_to_phones, normalize_arpabet

WORKSPACE = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model"
CACHE = WORKSPACE / "cache"


P2_CACHE = WORKSPACE.parent / "phase2/cache"


def load_extra(path):
    rows, audio, files, caches = [], {}, {}, {}
    for k, row in enumerate(load_manifest(path)):
        if "cache" in row:  # phase-2 manifests: pre-extracted 16 kHz segments keyed by row id
            name = row["cache"]
            if name not in caches:
                # a bare name is a phase-2 cache; a path ending in .npz (relative to the repository) is used as is
                caches[name] = load_audio(WORKSPACE.parents[2] / name if name.endswith(".npz")
                                          else P2_CACHE / f"{name}-audio.npz")
            rows.append({"id": row["id"], "phones": [normalize_arpabet(p) for p in row["phones"]],
                         "speaker": row.get("speaker")})
            audio[row["id"]] = caches[name][row["id"].split("#")[0]]  # "#k" = oversampled copy
            continue
        if row["audio"] not in files:
            rate, x = wavfile.read(row["audio"])
            x = x.astype(np.float32) / (32768 if x.dtype == np.int16 else 1)
            if x.ndim > 1:
                x = x.mean(1)
            if rate != 16000:
                g = math.gcd(rate, 16000)
                x = resample_poly(x, 16000 // g, rate // g).astype(np.float32)
            files = {row["audio"]: x}  # rows are grouped by file; keep one decoded file
        x = files[row["audio"]]
        if "start" in row:
            x = x[int(row["start"] * 16000):int(row["end"] * 16000)]
        phones = ([normalize_arpabet(p) for p in row["phones"]] if "phones" in row
                  else ipa_to_phones(row["ipa"], strict=True)[0])
        cid = row.get("id", f"{Path(path).stem}:{k}")
        rows.append({"id": cid, "phones": phones, "speaker": row.get("speaker")})
        audio[cid] = x
    return rows, audio


GRID = (1.0, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 16.0)


def bucket_shape(n_samples, max_seconds):
    """Fixed (rows, width) grid: few distinct MPS shapes keep allocator memory bounded."""
    for g in GRID:
        if n_samples <= g * 16000:
            return max(1, min(32, int(max_seconds // g))), int(g * 16000)
    raise ValueError("clip longer than the largest bucket")


def batches(rows, lengths, max_seconds, rng):
    groups = {}
    for r in rows:
        # 1.12x headroom: 0.9x speed perturbation lengthens a clip by 11%.
        groups.setdefault(bucket_shape(int(lengths[r["id"]] * 1.12), max_seconds), []).append(r)
    out = []
    for (b, w), members in groups.items():
        members = list(members)
        rng.shuffle(members)
        for i in range(0, len(members), b):
            out.append((members[i:i + b], b, w))
    rng.shuffle(out)
    return out


def param_groups(model, lr, decay, head_mult, weight_decay):
    layers = len(model.wavlm.encoder.layers)
    groups = {}
    for name, p in model.named_parameters():
        if not p.requires_grad:
            continue
        if name.startswith("lm_head") or name.startswith("inter_head"):
            scale = head_mult
        elif ".encoder.layers." in name:
            k = int(name.split(".encoder.layers.")[1].split(".")[0])
            scale = decay ** (layers - 1 - k)
        elif "encoder.layer_norm" in name:
            scale = 1.0
        else:  # feature projection, positional conv, masked_spec_embed
            scale = decay ** layers
        wd = 0.0 if p.ndim == 1 else weight_decay
        groups.setdefault((scale, wd), []).append(p)
    return [{"params": ps, "lr": lr * s, "base_lr": lr * s, "weight_decay": wd}
            for (s, wd), ps in groups.items()]


@torch.no_grad()
def evaluate_inner(model, rows, audio, device, max_seconds=60):
    model.eval()
    refs, hyps = [], []
    rows = sorted(rows, key=lambda r: len(audio[r["id"]]))
    i = 0
    while i < len(rows):
        j = i
        while j < len(rows) and len(audio[rows[j]["id"]]) * (j - i + 1) <= max_seconds * 16000:
            j += 1
        j = max(j, i + 1)
        chunk = rows[i:j]
        x, mask, lengths = normalize([audio[r["id"]] for r in chunk], device, bucket=16000)
        logits = model(x, attention_mask=mask).logits.float().cpu()
        for r, lg, n in zip(chunk, logits, lengths):
            ids = lg[:frames_for(n)].argmax(-1).tolist()
            seq, last = [], 0
            for t in ids:
                if t and t != last:
                    seq.append(ID_TO_PHONE[t])
                last = t
            refs.append(r["phones"]); hyps.append(seq)
        i = j
    model.train()
    return per(refs, hyps)


def prefetch(iterable, size=3):
    q = queue.Queue(size)
    sentinel = object()

    def work():
        for item in iterable:
            q.put(item)
        q.put(sentinel)
    threading.Thread(target=work, daemon=True).start()
    while (item := q.get()) is not sentinel:
        yield item


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run", type=Path)
    ap.add_argument("--epochs", type=int, default=12)
    ap.add_argument("--lr", type=float, default=3e-5)
    ap.add_argument("--llrd", type=float, default=0.9)
    ap.add_argument("--head-mult", type=float, default=5.0)
    ap.add_argument("--weight-decay", type=float, default=0.01)
    ap.add_argument("--warmup", type=float, default=0.1)
    ap.add_argument("--batch-seconds", type=float, default=32)
    ap.add_argument("--spec-time", type=float, default=0.05)
    ap.add_argument("--spec-feature", type=float, default=0.0)
    ap.add_argument("--layerdrop", type=float, default=0.1)
    ap.add_argument("--dropout", type=float, default=0.1)
    ap.add_argument("--noise-prob", type=float, default=0.5)
    ap.add_argument("--reverb-prob", type=float, default=0.2)
    ap.add_argument("--speed", default="0.9,1.0,1.1")
    ap.add_argument("--label-smoothing", type=float, default=0.0)
    ap.add_argument("--inter-layer", type=int, default=0)
    ap.add_argument("--inter-weight", type=float, default=0.3)
    ap.add_argument("--freeze-epochs", type=float, default=0.0, help="train head only for this many epochs")
    ap.add_argument("--seed", type=int, default=17)
    ap.add_argument("--extra", type=Path, action="append", default=[])
    ap.add_argument("--keep", type=int, default=3)
    ap.add_argument("--eval-every", type=float, default=1.0, help="epochs between inner evaluations")
    ap.add_argument("--amp", choices=["none", "fp16", "bf16"], default="none")
    ap.add_argument("--max-train-clips", type=int, default=0)
    ap.add_argument("--max-seconds", type=float, default=16.0, help="drop longer training clips")
    ap.add_argument("--student", type=Path, help="WavLM config/weights dir to train as a student")
    ap.add_argument("--teacher-lp", type=Path, help="npz of teacher log-probs (clean audio; disable speed aug)")
    ap.add_argument("--kd-weight", type=float, default=0.5)
    ap.add_argument("--init", type=Path, help="start from this Cadence checkpoint instead of released Pasketti")
    ap.add_argument("--eval-cal", action="store_true",
                    help="also log actual-phone PER on the phase-2 CAL cache (Preston/Torrington Eaton)")
    args = ap.parse_args()

    run = args.run
    run.mkdir(parents=True, exist_ok=True)
    (run / "args.json").write_text(json.dumps({k: str(v) if isinstance(v, Path) else v
                                               for k, v in vars(args).items()}, indent=2, default=str))
    random.seed(args.seed); np.random.seed(args.seed); torch.manual_seed(args.seed)
    rng = np.random.default_rng(args.seed)
    device = torch.device("cuda" if torch.cuda.is_available() else
                          "mps" if torch.backends.mps.is_available() else "cpu")
    loss_dev = torch.device("cpu") if device.type != "cuda" else device  # MPS: CTC loss on CPU (as v2.1)

    train_rows = load_manifest(CACHE / "train_outer.jsonl")
    audio = load_audio(CACHE / "train_outer-audio.npz")
    for path in args.extra:
        rows, extra_audio = load_extra(path)
        train_rows += rows
        audio.update(extra_audio)
    if args.max_train_clips:
        train_rows = train_rows[:args.max_train_clips]
    inner_rows = load_manifest(CACHE / "inner.jsonl")
    inner_audio = load_audio(CACHE / "inner-audio.npz")
    cal_rows, cal_audio = [], {}
    if args.eval_cal:
        cal_rows = [{"id": r["id"], "phones": r["actual_phones"]}
                    for r in load_manifest(P2_CACHE / "cal.jsonl") if r.get("actual_phones")]
        cal_audio = load_audio(P2_CACHE / "cal-audio.npz")
    train_rows = [r for r in train_rows if len(audio[r["id"]]) * 1.12 <= min(args.max_seconds, 16) * 16000]
    lengths = {r["id"]: len(audio[r["id"]]) for r in train_rows}
    print(f"training clips {len(train_rows)} hours {sum(lengths.values()) / 16000 / 3600:.3f}", flush=True)

    teacher = None
    if args.student:
        from .model import student_from
        model = student_from(args.student, args.spec_time, args.layerdrop, args.dropout)
        if args.teacher_lp:
            with np.load(args.teacher_lp) as data:
                teacher = {k.replace("__", ":"): data[k] for k in data.files}
    elif args.init:
        from .model import load_checkpoint, configure
        model = load_checkpoint(args.init, "cpu")
        model.requires_grad_(True)
        model.config.layerdrop = args.layerdrop
        configure(model, args.spec_time, args.spec_feature, args.layerdrop, args.dropout)
    else:
        model = from_pasketti(args.spec_time, args.spec_feature, args.layerdrop, args.dropout,
                              args.inter_layer or None)
    model.freeze_feature_encoder()
    model.to(device).train()
    groups = param_groups(model, args.lr, args.llrd, args.head_mult, args.weight_decay)
    opt = torch.optim.AdamW(groups, betas=(0.9, 0.98), eps=1e-8)
    augment = Augmenter(noise_prob=args.noise_prob, reverb_prob=args.reverb_prob,
                        speed=tuple(float(s) for s in args.speed.split(",")))

    steps_per_epoch = len(batches(train_rows, lengths, args.batch_seconds, np.random.default_rng(0)))
    total = steps_per_epoch * args.epochs
    warm = int(total * args.warmup)
    freeze_steps = int(steps_per_epoch * args.freeze_epochs)
    log = (run / "log.jsonl").open("a")
    best = []  # (per, epoch, path)
    step, start = 0, time.time()
    baseline = evaluate_inner(model, inner_rows, inner_audio, device)
    rec0 = {"epoch": 0, "inner_per": baseline}
    if cal_rows:
        rec0["cal_per"] = evaluate_inner(model, cal_rows, cal_audio, device)
    print(f"at init {rec0}", flush=True)
    log.write(json.dumps(rec0) + "\n"); log.flush()

    def make_items(epoch_batches):
        for b, n_rows, width in epoch_batches:
            xs = [augment(audio[r["id"]], rng)[:width] for r in b]
            ys = [[PHONE_TO_ID[p] for p in r["phones"]] for r in b]
            if teacher is not None:
                ys = (ys, [teacher.get(r["id"]) for r in b])
            yield xs, ys, n_rows, width

    epoch_float = 0.0
    for epoch in range(1, args.epochs + 1):
        epoch_batches = batches(train_rows, lengths, args.batch_seconds, rng)
        running, count = 0.0, 0
        for bi, (xs, ys, n_rows, width) in enumerate(prefetch(make_items(epoch_batches))):
            soft = None
            if teacher is not None:
                ys, soft = ys
            head_only = step < freeze_steps
            for g in opt.param_groups:
                scale = (step + 1) / max(warm, 1) if step < warm else \
                    0.5 * (1 + math.cos(math.pi * (step - warm) / max(total - warm, 1)))
                g["lr"] = g["base_lr"] * scale
            x, mask, lens = normalize(xs, device, width=width, rows=n_rows)
            ctx = torch.autocast(device.type, dtype=torch.float16 if args.amp == "fp16" else torch.bfloat16) \
                if args.amp != "none" else torch.autocast(device.type, enabled=False)
            with ctx:
                out = model(x, attention_mask=mask, output_hidden_states=bool(args.inter_layer))
            logits = out.logits.float()[:len(xs)]
            flen = torch.tensor([frames_for(n) for n in lens])
            targets = torch.tensor([t for y in ys for t in y])
            tlen = torch.tensor([len(y) for y in ys])
            lp = logits.log_softmax(-1)
            loss = F.ctc_loss(lp.transpose(0, 1).to(loss_dev), targets.to(loss_dev), flen.to(loss_dev),
                              tlen.to(loss_dev), blank=0, reduction="mean", zero_infinity=True)
            if args.label_smoothing:
                valid = torch.arange(lp.shape[1])[None, :] < flen[:, None]
                smooth = -(lp.cpu() * valid[..., None]).sum() / (valid.sum() * lp.shape[-1])
                loss = (1 - args.label_smoothing) * loss + args.label_smoothing * smooth
            if soft is not None and args.kd_weight:
                kd, frames = 0.0, 0
                for k, t_lp in enumerate(soft):
                    if t_lp is None:
                        continue
                    n = min(int(flen[k]), len(t_lp))
                    t = torch.from_numpy(t_lp[:n].astype(np.float32)).to(lp.device)
                    kd = kd + (t.exp() * (t - lp[k, :n])).sum()
                    frames += n
                if frames:
                    loss = (1 - args.kd_weight) * loss + args.kd_weight * (kd / frames).cpu()
            if args.inter_layer:
                h = out.hidden_states[args.inter_layer].float()[:len(xs)]
                ilp = model.inter_head(h).log_softmax(-1)
                iloss = F.ctc_loss(ilp.transpose(0, 1).cpu(), targets, flen, tlen, blank=0,
                                   reduction="mean", zero_infinity=True)
                loss = (1 - args.inter_weight) * loss + args.inter_weight * iloss
            loss.backward()
            if head_only:
                for n, p in model.named_parameters():
                    if not n.startswith("lm_head") and p.grad is not None:
                        p.grad = None
            torch.nn.utils.clip_grad_norm_([p for g in opt.param_groups for p in g["params"]], 5.0)
            opt.step(); opt.zero_grad(set_to_none=True)
            step += 1
            running += float(loss.detach()); count += 1
            if step % 50 == 0:
                mem = torch.mps.driver_allocated_memory() / 2**30 if device.type == "mps" else 0
                print(f"ep {epoch} step {step}/{total} loss {running / count:.4f} "
                      f"elapsed {time.time() - start:.0f}s mps {mem:.1f}GiB", flush=True)
                if device.type == "mps":
                    torch.mps.empty_cache()
            epoch_float = epoch - 1 + (bi + 1) / len(epoch_batches)
            mid = args.eval_every < 1 and bi + 1 == len(epoch_batches) // 2
            if bi + 1 == len(epoch_batches) or mid:
                inner = evaluate_inner(model, inner_rows, inner_audio, device)
                record = {"epoch": round(epoch_float, 3), "step": step, "train_loss": running / max(count, 1),
                          "inner_per": inner, "elapsed_s": round(time.time() - start, 1)}
                if cal_rows:
                    record["cal_per"] = evaluate_inner(model, cal_rows, cal_audio, device)
                print(json.dumps(record), flush=True)
                log.write(json.dumps(record) + "\n"); log.flush()
                path = run / f"ckpt-ep{epoch_float:.2f}"
                if len(best) < args.keep or inner < max(b[0] for b in best):
                    save_checkpoint(model, path, record)
                    best.append((inner, epoch_float, str(path)))
                    best.sort()
                    while len(best) > args.keep:
                        _, _, drop = best.pop()
                        for f in Path(drop).iterdir():
                            f.unlink()
                        Path(drop).rmdir()
                (run / "best.json").write_text(json.dumps(best, indent=2))
    save_checkpoint(model, run / "last", {"epoch": args.epochs, "step": step})
    (run / "done.json").write_text(json.dumps({"best": best, "elapsed_s": time.time() - start}, indent=2))
    print("done", best, flush=True)


if __name__ == "__main__":
    main()
