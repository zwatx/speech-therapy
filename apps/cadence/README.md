# Cadence (iPhone)

Speech-sound practice for children ages 6–12, set up by a parent. Four setup pages with an age dial lead into a 12-word sound check that picks sounds to practice. Ten-try sessions give feedback from the local analysis service, and progress comes only from stored real verdicts. Practice support, not diagnosis.

Replaces [`apps/ios-learner`](../ios-learner/README.md), which stays as a legacy archive.

## Build and test

Requires Xcode and XcodeGen. The deployment target is iOS 26.

```sh
cd apps/cadence
xcodegen generate            # Cadence.xcodeproj is generated and gitignored
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

Includes Swift Testing unit tests (`Tests/`) and XCUITests (`UITests/`): a smoke path with the Debug-only test service, a live path with the real microphone and an unreachable service, and a light/dark screenshot walk.

End to end against a running analysis service:

```sh
TEST_RUNNER_CADENCE_LIVE_SERVICE=1 xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:CadenceUITests/LiveServiceTests test
```

## Feedback service

Calls `POST /v1/analyze` and `GET /v1/health` (contract in `work/cadence-rebuild-20261204/CONTRACT.md`).

The default address `http://127.0.0.1:8765` reaches a service on your Mac from the simulator. On an iPhone, long-press the version line in Settings to open developer settings and enter your Mac's local address; only loopback and private IPv4 addresses are accepted. When unreachable, the app reports that feedback is off and still lets the child record and play back—never showing a made-up result.

Feedback follows contract v1.1. An error verdict can name nothing (what was heard and the pattern are both null); the app then says "Let's try the R again" and shows a placement tip. It names what was heard only when the service also names a validated pattern.

Example words use the voice chosen in Settings or the most natural installed English voice. Download Premium voices in the Settings app under Accessibility › Read & Speak › Voices.

## Layout

- `Sources/Analysis`: contract types, `AnalysisService`, `HTTPAnalysisService`, `TryOutcome`, and Debug-only `PreviewAnalysisService`. An on-device Core ML service can conform to `AnalysisService` later.
- `Sources/Flow`: `AppModel`, `TryController` (record → analyze), practice and sound-check session rules, and child-facing feedback copy.
- `Sources/Articulation`: layer 1, the lips and jaw mirror (ARKit blend shapes, per-child calibration, target-window check); the `AcousticGuide` seam for layer 2 ([`packages/cadence-acoustic-guide`](../../packages/cadence-acoustic-guide/README.md), not shown for now: `AppModel` passes no guide); and layer 3, the animated side-view diagrams (`MouthPlayer`, `MouthDiagram`).
- `Sources/Content`: CMUdict word library (892 words, license kept), placement cues for all 24 sounds, lip targets, and diagram placements.
- `Sources/Store`: single JSON file in Application Support (excluded from backup), progress math, and `Preferences.swift` (`UserDefaults` for hold/tap mic, example voice/speed, and spoken results; erasing practice data leaves preferences intact).
- `Sources/UI`: the iOS 26 interface. `Theme.swift` sets a paper-and-ink palette (tomato accent, green for clear, ochre for try again), New York serif for words, titles, and numbers, and Liquid Glass on controls only, never on content. `Components/` holds the glass controls, waveform, and hold-to-talk microphone. `Screens/` holds paged onboarding, the Today, Sounds, Progress, and Settings tabs, and the full-screen sound check and practice views.

## Debug launch arguments

- `-cadence-ui-test`: canned answers, silent recorder, in-memory store.
- `-cadence-memory-store` (with optional `-cadence-service-url <url>`): real recorder and HTTP service, nothing saved.
- `-CadenceFixtureAudio <wav>` (with optional `-CadencePracticeWord <word>`): fixed WAV through the real HTTP service (`LiveServiceTests`).
- `-cadence-light` / `-cadence-dark`: force light or dark mode.
- `-cadence-simulated-face`: moving stand-in face for the mirror on the simulator (no TrueDepth camera).
- `-cadence.holdToTalk NO` (UserDefaults): switch the microphone to tap to start and stop.
