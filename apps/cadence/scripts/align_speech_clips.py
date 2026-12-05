"""Times each sound inside the bundled word clips, so "Watch" can say one sound at a time.

Runs the Cadence phone recognizer over every Resources/Speech/word-*.m4a clip and forced-aligns
the word's dictionary pronunciation (the one the app teaches). Writes
Resources/Speech/word-sounds.json: {"rabbit": [["R", 0.03, 0.12], ...]} in seconds.

  cd research && PYTHONPATH=.:audio-head python ../apps/cadence/scripts/align_speech_clips.py \
      --bundle <model bundle dir>
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np
import wave

from cadence_model.analyzer import Analyzer
from cadence_model.score import forced_align

APP = Path(__file__).resolve().parents[1]
VOCAB = APP / "Sources/Content/PracticeVocabulary.swift"
SPEECH = APP / "Resources/Speech"
FRAME = 0.02  # seconds per recognizer frame


def clip_name(word: str) -> str:
    return "word-" + re.sub(r"[^a-z0-9]+", "-", word.lower()).strip("-")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", required=True)
    args = ap.parse_args()
    analyzer = Analyzer(args.bundle)
    rows = re.findall(r'\(\s*"([^"]+)",\s*"[^"]+",\s*"([^"]+)",\s*"[^"]*"\s*\)', VOCAB.read_text())
    out: dict[str, list[list]] = {}
    with tempfile.TemporaryDirectory() as tmp:
        wav = Path(tmp) / "clip.wav"
        for word, prons in rows:
            phones = prons.split("/")[0].split()
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000",
                            str(SPEECH / f"{clip_name(word)}.m4a"), str(wav)], check=True)
            with wave.open(str(wav)) as f:
                audio = np.frombuffer(f.readframes(f.getnframes()), np.int16).astype(np.float32) / 32768
            spans, _ = forced_align(analyzer.logprobs(audio), phones)
            duration = len(audio) / 16_000
            # Each sound runs from its first frame to the next sound's first frame, so the
            # slices tile the word with no gaps; the last runs to the end of the clip.
            starts = [a * FRAME for a, _ in spans]
            out[word] = [
                [phone, round(start, 3), round(starts[i + 1] if i + 1 < len(starts) else duration, 3)]
                for i, (phone, start) in enumerate(zip(phones, starts))
            ]
    (SPEECH / "word-sounds.json").write_text(json.dumps(out, separators=(",", ":")))
    print(f"aligned {len(out)} words")


if __name__ == "__main__":
    main()
