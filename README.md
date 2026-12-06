# Cadence

Speech practice for children ages 6–12, built for iPhone. A 12-word sound check picks sounds to practice, and a local child phone-recognition service gives feedback on each try. Cadence is practice support, not diagnosis, and does not replace a speech-language pathologist.

<p align="center">
  <img src="docs/media/cadence/home.png" width="200" alt="Today tab greeting Maya with the R sound up next, a Start practice button, practice days this week, and her three practice sounds">
  &nbsp;
  <img src="docs/media/cadence/check-results.png" width="200" alt="Sound check results ring showing 8 of 12 sounds clear, the clear sounds as letters, and a Not clear yet list">
  &nbsp;
  <img src="docs/media/cadence/practice-how-its-made.png" width="200" alt="Practice screen for the word thick with the side-view mouth diagram, a Hear it button, a waveform, and the hold-to-talk microphone">
  &nbsp;
  <img src="docs/media/cadence/practice-clear.png" width="200" alt="Practice feedback for the word thought saying That TH was clear, with replay and Next word buttons">
</p>

## How it works

Built in SwiftUI (Swift 6, iOS 26+, XcodeGen) at [`apps/cadence`](apps/cadence/README.md). No account or clinician setup is required.

- **Setup and sound check.** Four pages ask for an optional name and the child's age (6–12, on an age dial). The child then says 12 words covering `k g f v s z sh ch j l r th`. Results show how many sounds were clear, list the rest as "Not clear yet", suggest up to 3 sounds to practice, and let an adult adjust the list.
- **Practice sessions.** Hold the microphone to say each word while a live waveform tracks the voice (or switch to tap-to-record in Settings). Sessions run 10 tries per sound and end with a word-by-word summary. The rest of the app is in Today, Sounds, Progress, and Settings tabs. The library has 892 words across 24 consonant groups and 2,398 sound-position entries.
- **Mouth help in three layers.**
  - *How it's made:* animated side-view mouth diagrams for all 24 sounds, plus a "Hear it" button.
  - *Lips and jaw mirror:* optional TrueDepth face camera beside a front lip view that draws the child's live lips over a dashed target shape (ARKit blend shapes, per-child calibration, qualitative only; requires a TrueDepth iPhone).
  - *Live acoustic guide:* a real-time measure for R, S, SH, and TH from [`packages/cadence-acoustic-guide`](packages/cadence-acoustic-guide/README.md) (F3 for R; spectral centroid and peak prominence for S and SH; peak prominence for TH). It is not shown in the app for now: its Lower/Higher bar confused families during practice.
- **Positive-only feedback.** Each try returns "clear" or a neutral "not clear yet" (*"I couldn't hear a clear R that time. That's OK…"*). Cadence never tells a child they said a word wrong; noisy or unmatched recordings ask for another try.

## More screens

<p align="center">
  <img src="docs/media/cadence/practice-mirror.png" width="200" alt="Practice mirror with the face camera beside a front view of the lips, where the target lip shape is a dashed outline under the child's own lips">
  &nbsp;
  <img src="docs/media/cadence/sound-check-word.png" width="200" alt="Sound check word prompt for key, 1 of 12, with Hear it and the hold-to-talk microphone">
  &nbsp;
  <img src="docs/media/cadence/practice-not-clear.png" width="200" alt="Neutral feedback for the word thick: I couldn't hear a clear TH that time">
</p>

<p align="center">
  <img src="docs/media/cadence/sounds.png" width="200" alt="Sounds tab with the child's sounds on top and every sound grouped by where it's made">
  &nbsp;
  <img src="docs/media/cadence/progress.png" width="200" alt="Progress tab with totals, a five-week practice calendar, and recent tries by sound">
  &nbsp;
  <img src="docs/media/cadence/sound-detail.png" width="200" alt="R sound page titled R, as in rabbit, with the side-view mouth diagram and the target lip shape">
</p>

<p align="center">
  <img src="docs/media/cadence/session-summary.png" width="200" alt="Session summary after 10 TH words showing 7 clear words and the words practiced">
  &nbsp;
  <img src="docs/media/cadence/home-dark.png" width="200" alt="Today tab in dark mode">
</p>

## Speech model and API

The recognizer in [`research/cadence_model`](research/cadence_model/README.md) starts from `drivendata/pasketti-phonetic` (WavLM-large CTC), replaces its head with 39 ARPAbet phones plus flap, and fine-tunes the full network on JIBO Kids child speech.

Phone error rate on held-out JIBO Kids speakers:

| Condition | Released model | Fine-tuned |
| --- | ---: | ---: |
| Quiet | 20.7% | 17.8% |
| Household noise, 10 dB | 24.7% | 20.1% |
| Cafeteria noise, 10 dB | 30.9% | 24.9% |

**Scoring and validation.** CTC forced alignment and goodness-of-pronunciation features feed a gradient-boosted scorer with per-class thresholds and an "unsure" abstention. Guards check recording quality, speech presence, and word match:

- **Held-out test (48 children ages 4–5, Preston and Torrington Eaton TalkBank corpora):** "clear" verdicts were right 96.5% of the time. Error verdicts (v3) were right 90% overall, but no sound group met the 85% bar on mostly typical children, so error feedback is off in the shipped config after an independent review.
- **Guards:** wrong-word recordings triggered an error verdict under 1% across four sets; non-speech accepted 0/72.
- **On-device candidate:** int8 Core ML export is 303 MB and runs in 18 ms on a Mac GPU (not yet measured on iPhone).

**Loopback API.** The local service exposes two endpoints on `127.0.0.1:8765`:

- `POST /v1/analyze` — multipart form with a WAV recording and JSON metadata (prompted word, ARPAbet pronunciation, target phone indices).
- `GET /v1/health` — service status check.

## Data

Training and evaluation use non-commercial research datasets: TalkBank (PERCEPT-GFTA, Preston, Torrington Eaton, OCSC, ENNI), UltraSuite (CC BY-NC 4.0), and JIBO Kids. The corpora themselves (audio and transcripts) and the fine-tuned speech model weights are not checked in. `work/` is gitignored.

## Run it

You need macOS, Xcode, XcodeGen, and Python for the local model service.

1. **Start the analysis service** from `research/` (requires the local checkpoint and bundle, not checked in):

   ```sh
   PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 <python> -m cadence_model.server --port 8765
   ```

2. **Build and run the iOS app:**

   ```sh
   cd apps/cadence && xcodegen generate && open Cadence.xcodeproj
   ```

   Run the `Cadence` scheme on an iPhone simulator. Without the service running, the app shows that feedback is off and still lets you record and listen.

3. **Legacy apps** (Node.js and pnpm) — [`apps/ios-learner`](apps/ios-learner/README.md) is the earlier scripted demo with on-device Whisper ([earlier demo video](https://youtu.be/t8VXjMxVPBw)), and [`apps/clinician-web`](apps/clinician-web/README.md) is the research-only Next.js clinician portal:

   ```sh
   pnpm install
   pnpm ios:generate && open apps/ios-learner/CadenceLearner.xcodeproj
   pnpm dev    # clinician portal
   pnpm test   # JS, Swift contract, and iOS tests
   ```

## Layout

| Path | What it is |
| --- | --- |
| [`apps/cadence`](apps/cadence/README.md) | Current iOS app (SwiftUI, Swift 6, live model feedback) |
| [`packages/cadence-acoustic-guide`](packages/cadence-acoustic-guide/README.md) | Live acoustic guide Swift package (R, S, SH, TH) |
| [`packages/cadence-mouth-vision`](packages/cadence-mouth-vision/README.md) | On-device adult-research mouth-state package (`MouthStateNet`) |
| [`packages/cadence-pilot-kit`](packages/cadence-pilot-kit/README.md) | Adult-run S/Z pilot study recording kit |
| [`tools/pilot-rating`](tools/pilot-rating/README.md) | Offline browser tool for rating pilot recordings |
| [`research/cadence_model`](research/cadence_model/README.md) | Fine-tuned child phone recognizer, scorer, and loopback API |
| [`research/mouth_vision`](research/mouth_vision/README.md) | Training and evaluation code for `MouthStateNet` |
| [`apps/ios-learner`](apps/ios-learner/README.md) | Legacy scripted iOS demo with on-device Whisper |
| [`apps/clinician-web`](apps/clinician-web/README.md) | Research-only Next.js clinician portal |
| [`research/audio-head`](research/audio-head/README.md) | Earlier audio-head training and evaluation pipeline |
| [`research/visual-speech`](research/visual-speech/README.md) | Offline lip-geometry tooling for visual speech research |
| [`docs`](docs) | Screenshots, word-list source files, and catalog audit scripts and data |

## What's next

- Turn error feedback back on using single-word recordings from children ages 6–12 (including typically developing children) rated by a speech-language pathologist.
- Build a child-validated vision model for teeth and tongue visibility.
- Measure the Core ML model on a real iPhone.
