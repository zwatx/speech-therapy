"""Exact admission and occurrence binding for official TRAIN child ratings."""
from collections import defaultdict
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import wave

import numpy as np

from child_ctc_transfer.data import AUDIO_HEAD, REPO, sha256
from mdd_v1.inventory import normalize_arpabet
from multiphone_position_data import TARGETS, derive_positions
from speechocean_audit import mapping, pinned_bytes
from speechocean_r_annotation_sample import AUDIO, METADATA
from speechocean_r_label_audit import selected_json_objects

WORK = REPO / "work/model-improvement-20261130"
OUTPUT = WORK / "rating-xlsr"
POSITION_DATA = AUDIO_HEAD / "outputs/multiphone-20260927/position-data-v1"
PINS = {
    AUDIO / "train/wav.scp": "44b89d090fcb0be781c1bb275f4cf48aeb3694cdf9f02be52dd06b417ea67b8c",
    POSITION_DATA / "cohort.json": "3b70d6822cf02e3d4be50274b99853784a454d8fb80f939ade3940cb7b2a6864",
    POSITION_DATA / "splits.json": "39d05840ce0b8fef1b90a3c90cb45a41f263595c8d1be9ac4b4cc002e98fbcd2",
}
POSITION_FIELDS = (
    "id", "clipId", "speakerId", "age", "targetId", "targetPhone", "canonicalRaw",
    "targetWord", "wordIndex", "phoneIndex", "canonicalIndex", "raterScores",
    "raterCounts", "meanRating",
)


@dataclass(frozen=True)
class Clip:
    id: str
    child: str
    age: int
    fold: int
    audio: Path
    digest: str
    samples: int
    words: tuple
    word_phones: tuple

    @property
    def frames(self):
        return (self.samples - 400) // 320 + 1

    @property
    def phones(self):
        return [phone for word in self.word_phones for phone in word]

    @property
    def binding(self):
        return [self.id, self.child, self.age, self.fold, self.digest, self.samples,
                list(self.words), [list(word) for word in self.word_phones]]


def checked_bytes(path, digest):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Changed input: {path}")
    return data


def wav_path(root, utterance, speaker, entry):
    expected = f"WAVE/SPEAKER{speaker}/{utterance}.WAV"
    if entry != expected:
        raise ValueError("WAV mapping does not match official TRAIN identity")
    path = root / expected
    if path.resolve(strict=True) != root.resolve(strict=True) / expected:
        raise ValueError("WAV mapping cannot redirect outside the verified source identity")
    return path


def position_join(raw, historical):
    if (len(raw) != len(historical)
            or any(any(a[field] != b[field] for field in POSITION_FIELDS)
                   for a, b in zip(raw, historical, strict=True))):
        raise ValueError("Official vote/occurrence join differs from frozen position cohort")


def load_cohort():
    pinned = {path: checked_bytes(path, digest) for path, digest in PINS.items()}
    train = mapping(pinned_bytes(METADATA, "train/utt2spk"), r"\d{9}", r"\d{4}")
    ages = mapping(pinned_bytes(METADATA, "train/spk2age"), r"\d{4}", r"\d{1,3}")
    wavs = mapping(pinned[AUDIO / "train/wav.scp"], r"\d{9}", r"WAVE/SPEAKER\d{4}/\d{9}\.WAV")
    if len(train) != 2500 or len(ages) != 125 or set(train.values()) != ages.keys() or train.keys() != wavs.keys():
        raise ValueError("Official TRAIN roster differs")
    selected = {u for u, s in train.items() if 6 <= int(ages[s]) <= 12}
    if len(selected) != 1040 or len({train[u] for u in selected}) != 52:
        raise ValueError("Ages 6–12 TRAIN roster differs")
    aggregate, details = (selected_json_objects(pinned_bytes(METADATA, filename), selected)
                          for filename in ("resource/scores.json", "resource/scores-detail.json"))
    cohort = json.loads(pinned[POSITION_DATA / "cohort.json"])
    splits = json.loads(pinned[POSITION_DATA / "splits.json"])
    assignments = splits["speakerAssignments"]
    if (cohort["authorPartition"] != "train" or splits["authorPartition"] != "train"
            or cohort["authorTestObjectsDecoded"] is not False
            or assignments.keys() != ages.keys() or set(assignments.values()) != set(range(5))):
        raise ValueError("Frozen TRAIN cohort or fold lineage differs")
    cached_clips = {row["id"]: row for row in cohort["clips"]}
    cached_rows = defaultdict(list)
    for index, row in enumerate(cohort["rows"]):
        if row["clipId"] in selected:
            cached_rows[row["clipId"]].append(dict(row, sourceIndex=index))
    if len(cached_clips) != 2500 or cached_clips.keys() != train.keys():
        raise ValueError("Frozen clip roster differs")
    clips, rows = [], []
    for utterance in sorted(selected):
        speaker = train[utterance]
        age = int(ages[speaker])
        clip = cached_clips[utterance]
        official = aggregate[utterance]
        audio = wav_path(AUDIO, utterance, speaker, wavs[utterance])
        if (clip["speakerId"] != speaker or clip["age"] != age
                or clip["text"] != official["text"] or clip["words"] != official["words"]
                or sha256(audio) != clip["audioSha256"]):
            raise ValueError("Official clip identity does not match the archived binding")
        original = derive_positions(utterance, speaker, age, official, details[utterance])
        historical = cached_rows[utterance]
        position_join(original, historical)
        words = tuple(word["text"].upper() for word in official["words"])
        phones = tuple(tuple(normalize_arpabet(p) for p in word["phones"]) for word in official["words"])
        item = Clip(utterance, speaker, age, assignments[speaker], audio, clip["audioSha256"],
                    clip["sampleCount"], words, phones)
        if (item.phones != [normalize_arpabet(p) for p in clip["canonicalPhones"]]
                or any(len(word.split()) != 1 for word in words)
                or item.frames < len(item.phones) + sum(a == b for a, b in zip(item.phones, item.phones[1:]))):
            raise ValueError("Invalid canonical prompt or frame count")
        clips.append(item)
        rows.extend({field: row[field] for field in (*POSITION_FIELDS, "sourceIndex")} for row in historical)
    unique_wavs = defaultdict(set)
    for clip in clips:
        unique_wavs[clip.digest].add(clip.child)
    if (len(rows) != 9891 or len({row["id"] for row in rows}) != len(rows)
            or set(TARGETS) != {row["targetPhone"] for row in rows}
            or any(len(children) > 1 for children in unique_wavs.values())):
        raise ValueError("Population, position coverage, or cross-child WAV uniqueness differs")
    return clips, rows


def read_samples(clip):
    with clip.audio.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != clip.digest:
            raise ValueError("Waveform bytes differ from the admitted official TRAIN clip")
        stream.seek(0)
        with wave.open(stream, "rb") as wav:
            if (wav.getnchannels(), wav.getsampwidth(), wav.getframerate(), wav.getcomptype(),
                    wav.getnframes()) != (1, 2, 16000, "NONE", clip.samples):
                raise ValueError("Unexpected TRAIN WAV format or duration")
            pcm = wav.readframes(clip.samples)
    if len(pcm) != 2 * clip.samples:
        raise ValueError("Truncated TRAIN WAV")
    return np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768


def roster_binding(clips, rows):
    serialized = json.dumps({"clips": [clip.binding for clip in clips], "rows": rows},
                            separators=(",", ":"), sort_keys=True, allow_nan=False)
    return hashlib.sha256(serialized.encode()).hexdigest()
