"""Deterministic speaker and lexical cross-fit memberships on the TRAIN cohort."""
from dataclasses import dataclass
import hashlib

import numpy as np

WORD_SEED = "cadence-lexical-holdout-v1"
SETTINGS = ("crossed", "child_only")


def word_group(word):
    if not word or word != word.upper() or word.split() != [word]:
        raise ValueError("Expected an uppercase canonical word")
    return int.from_bytes(hashlib.sha256(f"{WORD_SEED}\0{word}".encode()).digest(), "big") % 5


@dataclass(frozen=True)
class Cell:
    setting: str
    child_fold: int
    word_fold: int | None
    fit: np.ndarray
    held: np.ndarray

    @property
    def key(self):
        base = f"{self.setting}-s{self.child_fold}"
        return base if self.word_fold is None else f"{base}-w{self.word_fold}"


def make_design(clips, rows):
    by_clip = {clip.id: clip for clip in clips}
    canonical_groups = {clip.id: {word_group(word) for word in clip.words} for clip in clips}
    votes = np.array([row["raterScores"] for row in rows])
    if votes.shape != (len(rows), 5) or not np.isin(votes, (0, 1, 2)).all():
        raise ValueError("Expected the exact five observed ratings at each occurrence")
    positions = np.array([row["wordIndex"] for row in rows])
    row_clips = [by_clip[row["clipId"]] for row in rows]
    children = np.array([clip.child for clip in row_clips])
    child_folds = np.array([clip.fold for clip in row_clips])
    if (not np.array_equal(children, [row["speakerId"] for row in rows])
            or not np.array_equal([clip.age for clip in row_clips], [row["age"] for row in rows])
            or any(clip.words[position] != row["targetWord"].upper()
                   for clip, position, row in zip(row_clips, positions, rows, strict=True))
            or not np.array_equal(np.column_stack([(votes == i).sum(axis=1) for i in range(3)]),
                                  [row["raterCounts"] for row in rows])):
        raise ValueError("Canonical word, child, or vote counts differ")
    for child in np.unique(children):
        if len(np.unique(child_folds[children == child])) != 1:
            raise ValueError("Child assigned to multiple folds")
    words = np.array([word_group(clip.words[position]) for clip, position in
                      zip(row_clips, positions, strict=True)])
    present = np.array([[fold in canonical_groups[clip.id] for fold in range(5)] for clip in row_clips])
    cells = []
    for setting in SETTINGS:
        coverage = np.zeros(len(rows), dtype=np.int8)
        for child_fold in range(5):
            for word_fold in range(5) if setting == "crossed" else (None,):
                fit = child_folds != child_fold
                held = child_folds == child_fold
                if word_fold is not None:
                    fit &= ~present[:, word_fold]
                    held &= words == word_fold
                if (not fit.any() or not held.any() or set(children[fit]) & set(children[held])
                        or (word_fold is not None and np.any(words[fit] == word_fold))):
                    raise ValueError("Empty or leaking cross-fit cell")
                coverage += held
                cells.append(Cell(setting, child_fold, word_fold, np.flatnonzero(fit), np.flatnonzero(held)))
        if not np.all(coverage == 1):
            raise ValueError("Each occurrence must be scored once per setting")
    return cells, child_folds, words, votes.astype(np.int8)


def support(cell, rows, votes):
    result = {}
    for key, indices in (("fit", cell.fit), ("held", cell.held)):
        result[key] = {
            "positions": len(indices), "utterances": len({rows[i]["clipId"] for i in indices}),
            "children": len({rows[i]["speakerId"] for i in indices}),
            "below_2_votes": int((votes[indices] < 2).sum()), "total_votes": int(votes[indices].size),
        }
    return result


def memberships(cells):
    return {cell.key: {"fit": cell.fit.tolist(), "held": cell.held.tolist()} for cell in cells}
