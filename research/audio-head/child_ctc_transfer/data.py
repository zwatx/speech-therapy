"""Admission and length-bucket batching for the fixed JIBO development transfer."""
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import random

import numpy as np
from scipy.io import wavfile

from mdd_v1.inventory import PHONE_TO_ID, JIBO_VERSION

AUDIO_HEAD = Path(__file__).resolve().parents[1]
CORPUS = AUDIO_HEAD / "outputs/jibo-kids"
STAGE_C = AUDIO_HEAD / "outputs/mdd_v1/stage-c"
REPO = AUDIO_HEAD.parents[1]
MODEL = REPO / "work/xlsr-timit-train-comparison-20261025/weights-v1"
WEIGHT_SHA256 = "0e3bde20ed7b252a48e69eddf7bd6d7eadc7dbacb06924148514e500ebad4b35"
SPLITS = {"train": (5865, 87), "dev": (553, 11)}
MANIFEST_PINS = {
    "child-split.json": "4e72f7b8ea6f334177943224373dd1616fdffe8048a270a8aa2f12604e0c1166",
    "manifest.jsonl": "e156be781e9fd0905f88d85ffb72a83ae38569a6618938ad6335e7a67061be8d",
}
SEEDS = (17, 29, 43)
INNER_SEED = "cadence-xlsr-jibo-inner-v1"


@dataclass(frozen=True)
class Clip:
    id: str
    child: str
    task: str
    audio: Path
    start: int
    stop: int
    samples: int
    digest: str
    phones: tuple[str, ...]

    @property
    def frames(self):
        return (self.samples - 400) // 320 + 1

    @property
    def targets(self):
        return tuple(PHONE_TO_ID[p] for p in self.phones)


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(path, value):
    temp = path.with_name(path.name + ".tmp")
    with temp.open("x") as stream:
        json.dump(value, stream, indent=2, allow_nan=False)
        stream.write("\n")
    temp.replace(path)


def load_split(partition):
    if partition not in SPLITS:
        raise ValueError("Only JIBO TRAIN and DEV are admitted")
    for name, expected in MANIFEST_PINS.items():
        if sha256(STAGE_C / name) != expected:
            raise ValueError("Frozen JIBO manifest or child assignments changed")
    assignments = json.loads((STAGE_C / "child-split.json").read_text())["children"]
    child_ids = {child for child, split in assignments.items() if split == partition}
    root = (CORPUS / "audio-release/jibo_release/data").resolve(strict=True)
    prefix = f'"split": "{partition}"'
    clips = []
    sessions = {}
    with (STAGE_C / "manifest.jsonl").open() as manifest:
        # Select the frozen manifest's serialized partition key before JSON
        # decoding. The mixed file is streamed; TEST records are not decoded.
        for line in manifest:
            if prefix not in line:
                continue
            row = json.loads(line)
            if (row["source"] != "jibo" or row["split"] != partition
                    or row["speaker"] not in child_ids or row["inventory"] != JIBO_VERSION):
                raise ValueError("JIBO split or inventory changed")
            audio = Path(row["audio"]).resolve(strict=True)
            if not audio.is_relative_to(root):
                raise ValueError("JIBO path is outside the public release")
            if sessions.setdefault(audio, row["speaker"]) != row["speaker"]:
                raise ValueError("Session assigned to multiple children")
            clip = Clip(
                row["id"], row["speaker"], row["task"], audio,
                round(row["start_seconds"] * 16000), round(row["end_seconds"] * 16000),
                round(row["duration_seconds"] * 16000), row["audio_sha256"],
                tuple(row["perceived"]),
            )
            if (clip.start < 0 or clip.stop <= clip.start or clip.frames < 1
                    or not clip.phones or set(clip.phones) - PHONE_TO_ID.keys()):
                raise ValueError("Invalid released interval or phones")
            clips.append(clip)
    if ((len(clips), len({clip.child for clip in clips})) != SPLITS[partition]
            or len({clip.id for clip in clips}) != len(clips)
            or {clip.child for clip in clips} != child_ids):
        raise ValueError("Frozen split membership changed")
    return sorted(clips, key=lambda clip: clip.id)


def check_disjoint(train, dev):
    for attribute in ("id", "child", "audio", "digest"):
        if {getattr(clip, attribute) for clip in train} & {getattr(clip, attribute) for clip in dev}:
            raise ValueError(f"TRAIN/DEV overlap on {attribute}")


def load_samples(clip):
    sample_rate, audio = wavfile.read(clip.audio, mmap=True)
    if sample_rate != 16000 or audio.ndim != 1:
        raise ValueError("JIBO audio must be mono and 16 kHz")
    samples = audio[clip.start:clip.stop].astype(np.float32)
    if audio.dtype == np.int16:
        samples /= 32768
    elif audio.dtype != np.float32:
        raise ValueError("Unexpected waveform dtype")
    if (len(samples) != clip.samples or not np.isfinite(samples).all()
            or hashlib.sha256(samples.tobytes()).hexdigest() != clip.digest):
        raise ValueError("Waveform differs from frozen TRAIN/DEV identity")
    return samples


def inner_children(train):
    children = sorted({clip.child for clip in train}, key=lambda child:
                      hashlib.sha256(f"{INNER_SEED}:{child}".encode()).digest())
    return frozenset(children[:12])


@dataclass(frozen=True)
class Batch:
    clips: tuple[Clip, ...]
    frames: int

    @property
    def samples(self):
        return (self.frames - 1) * 320 + 400


def make_batches(clips, max_rows, frame_budget, seed=None):
    rng = random.Random(seed)
    buckets = {}
    for clip in clips:
        frames = (clip.frames + 31) // 32 * 32
        buckets.setdefault(frames, []).append(clip)
    batches = []
    for frames, members in sorted(buckets.items()):
        width = min(max_rows, max(1, frame_budget // frames))
        members.sort(key=lambda clip: clip.id)
        if seed is not None:
            rng.shuffle(members)
        for offset in range(0, len(members), width):
            batches.append(Batch(tuple(members[offset:offset + width]), frames))
    if seed is not None:
        rng.shuffle(batches)
    return batches
