"""Renders the bundled example-word clips with Kokoro-82M (Apache-2.0).

Every practice word is spoken from its CMUdict pronunciation (with stress), not from
spelling, so the target sound is always the one the app teaches. Output is small mono AAC
in Resources/Speech/word-<word>.m4a. The app plays a clip when one exists and falls back to
the system voice otherwise.

  python render_speech_clips.py --kokoro-dir <dir with kokoro-v1.0.onnx, voices-v1.0.bin> \
      --cmudict <cmudict.dict> [--voice af_heart] [--speed 0.9] [--only rabbit,sun]

Needs kokoro-onnx, onnxruntime, numpy, soundfile, soxr, and macOS `afconvert`.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np
import onnxruntime as rt
import soundfile as sf
import soxr
from kokoro_onnx import Kokoro

APP = Path(__file__).resolve().parents[1]
VOCAB = APP / "Sources/Content/PracticeVocabulary.swift"
SOUNDS = APP / "Sources/Domain/Sound.swift"
OUT = APP / "Resources/Speech"
SR = 24_000

# ARPAbet -> the misaki IPA Kokoro was trained on (stress mark goes right before the vowel).
CONSONANTS = {
    "B": "b", "CH": "ʧ", "D": "d", "DH": "ð", "F": "f", "G": "ɡ", "HH": "h", "JH": "ʤ",
    "K": "k", "L": "l", "M": "m", "N": "n", "NG": "ŋ", "P": "p", "R": "ɹ", "S": "s",
    "SH": "ʃ", "T": "t", "TH": "θ", "V": "v", "W": "w", "Y": "j", "Z": "z", "ZH": "ʒ",
}
VOWELS = {
    "AA": "ɑ", "AE": "æ", "AO": "ɔ", "AW": "W", "AY": "I", "EH": "ɛ", "EY": "A",
    "IH": "ɪ", "IY": "i", "OW": "O", "OY": "Y", "UH": "ʊ", "UW": "u",
}


def to_ipa(phones: list[str]) -> str:
    out = []
    for phone in phones:
        base, stress = re.fullmatch(r"([A-Z]+)([012]?)", phone).groups()
        if base in CONSONANTS:
            out.append(CONSONANTS[base])
            continue
        mark = {"1": "ˈ", "2": "ˌ"}.get(stress, "")
        if base == "AH":
            vowel = "ʌ" if stress in ("1", "2") else "ə"
        elif base == "ER":
            vowel = "ɜɹ" if stress in ("1", "2") else "əɹ"
        else:
            vowel = VOWELS[base]
        out.append(mark + vowel)
    return "".join(out)


def load_cmudict(path: Path) -> dict[str, list[list[str]]]:
    entries: dict[str, list[list[str]]] = {}
    for line in path.read_text(encoding="latin-1").splitlines():
        if not line or line.startswith(";;;"):
            continue
        parts = line.split("#")[0].split()
        entries.setdefault(re.sub(r"\(\d+\)$", "", parts[0]).lower(), []).append(parts[1:])
    return entries


def vocabulary() -> list[tuple[str, str, list[str]]]:
    """(display word, CMUdict word, first unstressed pronunciation) for every practice word."""
    # Long entries wrap onto several lines in the Swift source.
    rows = re.findall(r'\(\s*"([^"]+)",\s*"([^"]+)",\s*"([^"]+)",\s*"[^"]*"\s*\)', VOCAB.read_text())
    return [(word, source, prons.split("/")[0].split()) for word, source, prons in rows]


def clip_name(word: str) -> str:
    """Matches WordSpeaker.clipName(for:) in the app."""
    return "word-" + re.sub(r"[^a-z0-9]+", "-", word.lower()).strip("-")


def stressed(cmu: dict[str, list[list[str]]], source: str, plain: list[str]) -> list[str]:
    for pron in cmu.get(source.lower(), []):
        if [re.sub(r"\d", "", p) for p in pron] == plain:
            return pron
    raise KeyError(f"{source}: no CMUdict entry matches {' '.join(plain)}")


def finish(audio: np.ndarray, sr: int) -> np.ndarray:
    audio = soxr.resample(np.asarray(audio, np.float32), sr, SR)
    # Trim to the voice, keep a short natural lead-in and tail.
    level = np.abs(audio)
    voiced = np.flatnonzero(level > 0.02 * level.max())
    start = max(0, voiced[0] - int(0.03 * SR))
    end = min(len(audio), voiced[-1] + int(0.08 * SR))
    audio = audio[start:end]
    fade = int(0.01 * SR)
    audio[:fade] *= np.linspace(0, 1, fade)
    audio[-fade:] *= np.linspace(1, 0, fade)
    # Even loudness across words: RMS of the voiced part to about -20 dBFS, peaks below -1 dBFS.
    rms = float(np.sqrt(np.mean(audio[np.abs(audio) > 0.02 * level.max()] ** 2))) or 1.0
    audio *= 10 ** (-20 / 20) / rms
    peak = float(np.max(np.abs(audio)))
    if peak > 10 ** (-1 / 20):
        audio *= 10 ** (-1 / 20) / peak
    return audio


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--kokoro-dir", type=Path, required=True)
    ap.add_argument("--cmudict", type=Path, required=True)
    ap.add_argument("--voice", default="af_heart")
    ap.add_argument("--speed", type=float, default=0.9)
    ap.add_argument("--only", default="")
    args = ap.parse_args()

    options = rt.SessionOptions()
    options.intra_op_num_threads = 4
    session = rt.InferenceSession(
        str(args.kokoro_dir / "kokoro-v1.0.onnx"), options, providers=["CPUExecutionProvider"])
    kokoro = Kokoro.from_session(session, str(args.kokoro_dir / "voices-v1.0.bin"))
    cmu = load_cmudict(args.cmudict)

    words = vocabulary()
    # Sound examples ("ball", "rabbit") are spoken too; all are in the practice library.
    examples = set(re.findall(r'example: "([^"]+)"', SOUNDS.read_text()))
    missing = examples - {w for w, _, _ in words}
    if missing:
        raise SystemExit(f"examples not in the library: {sorted(missing)}")
    only = {w for w in args.only.split(",") if w}

    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for word, source, plain in words:
            if only and word not in only:
                continue
            ipa = to_ipa(stressed(cmu, source, plain))
            audio, sr = kokoro.create(ipa + ".", voice=args.voice, speed=args.speed,
                                      is_phonemes=True, trim=True)
            wav = Path(tmp) / "clip.wav"
            sf.write(wav, finish(audio, sr), SR, subtype="PCM_16")
            out = OUT / f"{clip_name(word)}.m4a"
            subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "40000", str(wav),
                            str(out)], check=True)
            print(word, ipa, out.name, flush=True)


if __name__ == "__main__":
    main()
