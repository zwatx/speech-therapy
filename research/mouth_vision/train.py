"""Train MouthStateNet.

Stage `weak`: viseme classification from forced-alignment phones (all frames of train talkers)
plus the `mouth_visible` head on synthetic corruptions. Stage `finetune`: the seven visible
labels from manual labels (train talkers), keeping the weak viseme loss on a rehearsal sample.

    python -I train.py --stage weak --frames frames.tsv --crop-root crops --out runs/weak
    python -I train.py --stage finetune --init runs/weak/best.pt --labels manual.tsv \
        --frames frames.tsv --crop-root crops --out runs/ft

Run with `python -I` when reading crops derived from downloaded data. The script directory is
added to sys.path explicitly for the local `mouthnet` module.
"""

import argparse
import json
import math
import os
import pathlib
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np  # noqa: E402
import torch  # noqa: E402
import torch.nn.functional as F  # noqa: E402
from PIL import Image  # noqa: E402
from torch.utils.data import DataLoader, Dataset  # noqa: E402
from torchvision.transforms import v2  # noqa: E402

from mouthnet import LABELS, MEAN, STD, VISEMES, MouthStateNet, parse_code  # noqa: E402

VIS_INDEX = {v: i for i, v in enumerate(VISEMES)}


def read_tsv(path: str) -> list[dict]:
    lines = pathlib.Path(path).read_text().splitlines()
    head = lines[0].split("\t")
    return [dict(zip(head, l.split("\t"))) for l in lines[1:] if l]


def weak_items(frames: list[dict], splits: set[str], every: int, pos_lo: float, pos_hi: float) -> list[tuple]:
    out = []
    for r in frames:
        if r["split"] not in splits or r["visibility"] not in ("clear", "geometry_only") or r["viseme"] == "NA":
            continue
        if int(r["frame"]) % every:
            continue
        pos = float(r["phone_pos"])
        # Phone centre only; short phones (< 3 frames) keep any frame.
        if float(r["phone_dur"]) >= 0.125 and not (pos_lo <= pos <= pos_hi):
            continue
        out.append((r["crop"], VIS_INDEX[r["viseme"]], None, None, 1.0))
    return out


def manual_items(labels: list[dict], splits: set[str]) -> list[tuple]:
    out = []
    for r in labels:
        if r["split"] not in splits:
            continue
        t, m, mv = parse_code(r["code"])
        out.append((r["crop"], -1, t, m, mv))
    return out


class Crops(Dataset):
    def __init__(self, root: str, items: list[tuple], train: bool, p_negative: float):
        self.root = pathlib.Path(root)
        self.items = items
        self.train = train
        self.p_negative = p_negative
        self.aug = v2.Compose([
            v2.RandomHorizontalFlip(),
            v2.RandomAffine(degrees=8, translate=(0.06, 0.06), scale=(0.9, 1.1)),
            v2.ColorJitter(0.35, 0.35, 0.3, 0.04),
            v2.RandomGrayscale(0.05),
            v2.RandomApply([v2.GaussianBlur(5, sigma=(0.1, 1.2))], p=0.2),
        ])
        self.norm = v2.Normalize(MEAN, STD)

    def __len__(self) -> int:
        return len(self.items)

    def load(self, rel: str) -> torch.Tensor:
        img = Image.open(self.root / rel).convert("RGB")
        return torch.from_numpy(np.asarray(img).copy()).permute(2, 0, 1)  # uint8 3xHxW

    def corrupt(self, x: torch.Tensor) -> torch.Tensor:
        """Synthetic 'not a clear mouth' views. uint8 3x128x128."""
        kind = random.choice(["occlude", "occlude", "blur", "nose", "dark", "noise"])
        x = x.clone()
        if kind == "occlude":
            w = random.randint(70, 128)
            h = random.randint(50, 100)
            cx = random.randint(44, 84)
            cy = random.randint(55, 85)
            x0, x1 = max(0, cx - w // 2), min(128, cx + w // 2)
            y0, y1 = max(0, cy - h // 2), min(128, cy + h // 2)
            style = random.random()
            if style < 0.4:  # flat skin-like or random colour (a hand, a cup)
                base = x[:, :20, :20].float().mean(dim=(1, 2)) if random.random() < 0.6 else torch.rand(3) * 255
                patch = base.view(3, 1, 1) + torch.randn(3, y1 - y0, x1 - x0) * random.uniform(2, 20)
            elif style < 0.7:  # another region of the same crop, stretched (cheek/nose texture)
                src = x[:, :40, :].float().unsqueeze(0)
                patch = F.interpolate(src, size=(y1 - y0, x1 - x0), mode="bilinear", align_corners=False)[0]
            else:  # smooth gradient (finger/object)
                g = torch.linspace(0, 1, x1 - x0).view(1, 1, -1)
                a, b = torch.rand(3, 1, 1) * 255, torch.rand(3, 1, 1) * 255
                patch = a + (b - a) * g + torch.zeros(3, y1 - y0, 1)
            x[:, y0:y1, x0:x1] = patch.clamp(0, 255).to(torch.uint8)
        elif kind == "blur":
            x = v2.functional.gaussian_blur(x, kernel_size=31, sigma=random.uniform(7, 12))
        elif kind == "nose":
            top = x[:, : random.randint(30, 45), :].unsqueeze(0).float()
            x = F.interpolate(top, size=(128, 128), mode="bilinear", align_corners=False)[0].clamp(0, 255).to(torch.uint8)
        elif kind == "dark":
            x = (x.float() * random.uniform(0.03, 0.1) + torch.randn_like(x.float()) * 2).clamp(0, 255).to(torch.uint8)
        else:
            x = (torch.rand_like(x.float()) * 255).to(torch.uint8)
        return x

    def __getitem__(self, i: int):
        rel, vis, targets, mask, mv = self.items[i]
        x = self.load(rel)
        t = torch.tensor(targets if targets is not None else [0.0] * len(LABELS))
        m = torch.tensor(mask if mask is not None else [0.0] * len(LABELS))
        mv = float(mv)
        vis = int(vis)
        if self.train:
            x = self.aug(x)
            if random.random() < self.p_negative:
                x = self.corrupt(x)
                t = torch.zeros(len(LABELS))
                m = torch.zeros(len(LABELS))
                mv = 0.0
                vis = -1
        x = self.norm(x.float() / 255.0)
        return x, t, m, torch.tensor(mv), torch.tensor(vis)


def _worker_init(_: int) -> None:
    torch.set_num_threads(1)


def average_precision(scores: np.ndarray, labels: np.ndarray) -> float:
    if labels.sum() == 0 or labels.sum() == len(labels):
        return float("nan")
    order = np.argsort(-scores)
    l = labels[order]
    tp = np.cumsum(l)
    precision = tp / np.arange(1, len(l) + 1)
    return float((precision * l).sum() / l.sum())


@torch.no_grad()
def predict(net, loader, device) -> dict:
    net.eval()
    probs, vis_logits, targets, masks, vis = [], [], [], [], []
    for x, t, m, mv, v in loader:
        logits, vl = net(x.to(device, non_blocking=True))
        probs.append(torch.sigmoid(logits.float()).cpu())
        vis_logits.append(vl.float().cpu())
        targets.append(t)
        masks.append(m)
        vis.append(v)
    return {
        "probs": torch.cat(probs).numpy(),
        "vis_logits": torch.cat(vis_logits).numpy(),
        "targets": torch.cat(targets).numpy(),
        "masks": torch.cat(masks).numpy(),
        "vis": torch.cat(vis).numpy(),
    }


def summarize(p: dict) -> dict:
    out = {}
    v = p["vis"]
    if (v >= 0).any():
        out["viseme_acc"] = float((p["vis_logits"][v >= 0].argmax(1) == v[v >= 0]).mean())
    aps = []
    for k, name in enumerate(LABELS):
        sel = p["masks"][:, k] > 0
        if sel.sum() > 0:
            ap = average_precision(p["probs"][sel, k], p["targets"][sel, k])
            out[f"ap_{name}"] = ap
            if not math.isnan(ap):
                aps.append(ap)
    if aps:
        out["mean_ap"] = float(np.mean(aps))
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--stage", choices=["weak", "finetune"], required=True)
    ap.add_argument("--frames", required=True)
    ap.add_argument("--labels")
    ap.add_argument("--crop-root", required=True)
    ap.add_argument("--init")
    ap.add_argument("--out", required=True)
    ap.add_argument("--epochs", type=int, default=6)
    ap.add_argument("--batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=2e-3)
    ap.add_argument("--workers", type=int, default=8)
    ap.add_argument("--device", default="cuda" if torch.cuda.is_available() else "cpu")
    ap.add_argument("--every", type=int, default=2, help="keep every Nth frame for weak items")
    ap.add_argument("--rehearsal", type=int, default=20000, help="weak items per finetune epoch")
    ap.add_argument("--manual-repeat", type=int, default=4, help="manual items repeated per epoch")
    ap.add_argument("--p-negative", type=float, default=0.12)
    ap.add_argument("--viseme-weight", type=float, default=1.0)
    ap.add_argument("--seed", type=int, default=20261204)
    ap.add_argument("--amp", action="store_true")
    ap.add_argument("--threads", type=int, default=0, help="torch threads in the main process (0 = default)")
    ap.add_argument("--nfolds", type=int, default=0, help="talker-grouped CV over train+val talkers")
    ap.add_argument("--fold", type=int, default=-1, help="held-out fold; -1 = train on all train+val")
    ap.add_argument("--pos-weight-cap", type=float, default=1.0, help="BCE pos_weight = min(cap, neg/pos)")
    a = ap.parse_args()

    if a.threads:
        torch.set_num_threads(a.threads)
    random.seed(a.seed)
    np.random.seed(a.seed)
    torch.manual_seed(a.seed)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    device = torch.device(a.device)
    frames = read_tsv(a.frames)

    weak_train = weak_items(frames, {"train"}, a.every, 0.2, 0.8)
    weak_val = weak_items(frames, {"val"}, 4, 0.3, 0.7)
    manual = read_tsv(a.labels) if a.labels else []
    man_train = manual_items(manual, {"train"})
    man_val = manual_items(manual, {"val"})
    held_out: list[tuple] = []
    if a.nfolds:
        # Talker-grouped folds over train+val talkers; sentence-list pairs stay together.
        talkers = sorted({r["crop"].split("/")[0] for r in manual if r["split"] in ("train", "val")})
        groups = {t: t for t in talkers}
        for x, y in (("s6", "s29"), ("s25", "s26")):
            if x in groups and y in groups:
                groups[y] = x
        units = sorted(set(groups.values()))
        random.Random(a.seed).shuffle(units)
        fold_of = {u: i % a.nfolds for i, u in enumerate(units)}
        def fold(crop: str) -> int:
            return fold_of[groups[crop.split("/")[0]]]
        pool = man_train + man_val
        held_out = [i for i in pool if fold(i[0]) == a.fold]
        man_train = [i for i in pool if fold(i[0]) != a.fold]
        man_val = held_out
        out_talkers = sorted({i[0].split("/")[0] for i in held_out})
        weak_train = [i for i in weak_train if i[0].split("/")[0] not in out_talkers]
        print(f"fold {a.fold}/{a.nfolds}: held-out talkers {out_talkers}", flush=True)
    print(f"weak train {len(weak_train)}, weak val {len(weak_val)}, manual train {len(man_train)}, manual val {len(man_val)}", flush=True)

    net = MouthStateNet(pretrained=a.init is None).to(device)
    if a.init:
        net.load_state_dict(torch.load(a.init, map_location="cpu"))
    opt = torch.optim.AdamW(net.parameters(), lr=a.lr, weight_decay=1e-4)
    pos_weight = torch.ones(len(LABELS))
    if man_train and a.pos_weight_cap > 1:
        tt = np.array([i[2] for i in man_train])
        mm = np.array([i[3] for i in man_train])
        pos = (tt * mm).sum(0)
        neg = ((1 - tt) * mm).sum(0)
        pos_weight = torch.tensor(np.clip(neg / np.maximum(pos, 1), 1, a.pos_weight_cap), dtype=torch.float32)
        print("pos_weight", [round(float(w), 2) for w in pos_weight], flush=True)
    pos_weight = pos_weight.to(device)

    def epoch_items() -> list[tuple]:
        if a.stage == "weak":
            return weak_train
        return random.sample(weak_train, min(a.rehearsal, len(weak_train))) + man_train * a.manual_repeat

    steps_per_epoch = math.ceil(len(epoch_items()) / a.batch)
    total = steps_per_epoch * a.epochs
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=a.lr, total_steps=total, pct_start=0.15)
    eval_sets = {"weak_val": weak_val}
    if man_val:
        eval_sets["manual_val"] = man_val
    loaders = {
        k: DataLoader(Crops(a.crop_root, v, False, 0), batch_size=a.batch, num_workers=a.workers, worker_init_fn=_worker_init)
        for k, v in eval_sets.items()
    }
    scaler_ctx = torch.autocast(device_type=device.type, dtype=torch.bfloat16) if a.amp else torch.autocast(device_type=device.type, enabled=False)
    history = []
    best = -1.0
    for epoch in range(a.epochs):
        net.train()
        items = epoch_items()
        loader = DataLoader(Crops(a.crop_root, items, True, a.p_negative), batch_size=a.batch, shuffle=True,
                            num_workers=a.workers, drop_last=True, worker_init_fn=_worker_init, persistent_workers=False, pin_memory=device.type == "cuda")
        t0 = time.time()
        running = {"label": 0.0, "mv": 0.0, "vis": 0.0}
        n = 0
        for x, t, m, mv, v in loader:
            x, t, m, mv, v = (z.to(device, non_blocking=True) for z in (x, t, m, mv, v))
            with scaler_ctx:
                logits, vl = net(x)
            logits = logits.float()
            vl = vl.float()
            label_loss = (F.binary_cross_entropy_with_logits(logits[:, : len(LABELS)], t, reduction="none", pos_weight=pos_weight) * m).sum() / m.sum().clamp(min=1)
            mv_loss = F.binary_cross_entropy_with_logits(logits[:, len(LABELS)], mv)
            vis_loss = F.cross_entropy(vl, v, ignore_index=-1) if (v >= 0).any() else torch.zeros((), device=device)
            loss = label_loss + 0.3 * mv_loss + a.viseme_weight * vis_loss
            opt.zero_grad(set_to_none=True)
            loss.backward()
            opt.step()
            if sched.last_epoch < total - 1:
                sched.step()
            running["label"] += float(label_loss)
            running["mv"] += float(mv_loss)
            running["vis"] += float(vis_loss)
            n += 1
            if n % 100 == 0:
                print(f"  ep{epoch} step {n}/{len(loader)} " + " ".join(f"{k} {v / n:.4f}" for k, v in running.items()), flush=True)
        record = {"epoch": epoch, "seconds": time.time() - t0, **{f"train_{k}": v / max(n, 1) for k, v in running.items()}}
        for k, l in loaders.items():
            s = summarize(predict(net, l, device))
            record.update({f"{k}_{kk}": vv for kk, vv in s.items()})
        history.append(record)
        print(json.dumps(record), flush=True)
        score = record.get("manual_val_mean_ap", record.get("weak_val_viseme_acc", 0.0))
        torch.save(net.state_dict(), out / "last.pt")
        if score > best:
            best = score
            torch.save(net.state_dict(), out / "best.pt")
        (out / "history.json").write_text(json.dumps(history, indent=1))
    print("best", best)
    if held_out:
        p = predict(net, loaders["manual_val"], device)
        np.savez(out / "oof.npz", crops=np.array([i[0] for i in held_out]), probs=p["probs"],
                 targets=p["targets"], masks=p["masks"])
        print("wrote", out / "oof.npz", flush=True)


if __name__ == "__main__":
    main()
