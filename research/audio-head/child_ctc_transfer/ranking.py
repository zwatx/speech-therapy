"""Auxiliary CTC ranking for one naturally plausible deleted consonant."""
import hashlib

import torch
from torch.nn import functional as F

CONSONANTS = frozenset("B CH D DH F G HH JH K L M N NG P R S SH T TH V W Y Z ZH".split())
RANKING = "consonant-deletion-margin-v1"
MARGIN = .5
WEIGHT = .1


def deleted_targets(batch, seed):
    rows, targets, lengths = [], [], []
    for index, clip in enumerate(batch.clips):
        eligible = [position for position, phone in enumerate(clip.phones) if phone in CONSONANTS]
        if len(clip.phones) <= 1 or not eligible:
            continue
        digest = hashlib.sha256(f"cadence-deletion-rank-v1:{seed}:{clip.id}".encode()).digest()
        position = eligible[int.from_bytes(digest, "big") % len(eligible)]
        alternative = clip.targets[:position] + clip.targets[position + 1:]
        rows.append(index)
        targets.extend(alternative)
        lengths.append(len(alternative))
    return rows, targets, lengths


def ranked_ctc(log_probs, targets, lengths, target_lengths, batch, seed):
    reference = F.ctc_loss(log_probs, targets, lengths, target_lengths, blank=0, reduction="none")
    original = (reference / target_lengths).mean()
    eligible, alternatives, alternative_lengths = deleted_targets(batch, seed)
    if not eligible:
        return original
    rows = torch.tensor(eligible)
    negative = F.ctc_loss(
        log_probs.index_select(1, rows), torch.tensor(alternatives),
        lengths.index_select(0, rows), torch.tensor(alternative_lengths),
        blank=0, reduction="none",
    )
    return original + WEIGHT * F.softplus(MARGIN + reference.index_select(0, rows) - negative).mean()
