# Cadence

**Speech practice for kids ages 6–12, built for iPhone.** A short sound check finds a sound to work on, targeted practice follows, and a recheck closes the loop. It needs no account, clinician, or network connection.

[![Watch the Cadence demo on YouTube](https://img.youtube.com/vi/t8VXjMxVPBw/maxresdefault.jpg)](https://youtu.be/t8VXjMxVPBw)

▶︎ **[Watch the demo](https://youtu.be/t8VXjMxVPBw)**

<p align="center">
  <img src="docs/media/sound-check-light.png" width="260" alt="Cadence sound check for the word boat, in light mode">
  &nbsp;&nbsp;
  <img src="docs/media/sound-check-dark.png" width="260" alt="Cadence sound check for the word boat, in dark mode">
</p>

## What's inside

- **On-device speech.** Whisper runs locally through Core ML for whole-word recognition. Recordings stay in temporary local files and never leave the phone.
- **TrueDepth face tracking.** ARKit face anchors and blend shapes drive a live mouth-movement preview during practice.
- **A practice library of 892 words.** It covers 24 consonant groups and 2,398 sound-position entries derived from CMUdict, with beginning, middle, and end browsing.
- **Child pronunciation research.** A PyTorch pipeline trains rating heads on WavLM and wav2vec 2.0 encoders for ages 6–12, with fixed-seed replication, held-out evaluation, and nonspeech and noise robustness checks.
- **Visual speech research.** A macOS tool extracts lip geometry with Vision face landmarks for future audio-visual models.
- **A clinician portal.** A Next.js app handles consent, enrollment, assignments, and evidence review, with Playwright and axe accessibility tests.

## Status

This is a prototype, not a diagnostic tool. The demo flow uses **scripted** pronunciation outcomes so it can show the full experience; it doesn't score real recordings. The sound-level models are research candidates, not validated clinical judgments, and Cadence doesn't replace a speech-language pathologist. The [presentation routine](docs/consumer-assessment/cac-presentation-routine-20261025.md) and [model roadmap](docs/model/model-development-roadmap.md) describe the current evidence.

## Run it

You need macOS, Xcode, XcodeGen, Node.js, and pnpm.

```sh
pnpm install
pnpm ios:generate && open apps/ios-learner/CadenceLearner.xcodeproj   # iOS app
pnpm dev                                                              # clinician portal
pnpm test                                                             # JS, Swift contract, and iOS tests
```

The scripted demo runs in any iPhone simulator. The face preview needs a TrueDepth device. Whisper weights aren't checked in; see the [iOS guide](apps/ios-learner/README.md).

## Layout

| Path | What it is |
| --- | --- |
| [`apps/ios-learner`](apps/ios-learner/README.md) | SwiftUI app |
| [`apps/clinician-web`](apps/clinician-web/README.md) | Next.js clinician portal |
| [`packages`](packages) | Shared contracts, scoring, persistence, and audio adapters |
| [`research/audio-head`](research/audio-head/README.md) | Audio model training and evaluation |
| [`research/visual-speech`](research/visual-speech/README.md) | Lip-geometry tooling |
| [`docs`](docs) | Architecture, model results, and verification reports |
