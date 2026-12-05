# Cadence (iPhone)

Speech-sound practice for children 6–12, set up by a parent. A short sound check finds the
sounds worth practicing; ten-try sessions give feedback on each try from the analysis
service; progress comes only from stored real verdicts. Practice support, not a diagnosis.

This app replaces `apps/ios-learner`, which stays as a legacy archive.

## Build and test

```sh
cd apps/cadence
xcodegen generate            # Cadence.xcodeproj is generated and gitignored
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

Tests: Swift Testing unit tests (`Tests/`) and XCUITests (`UITests/`): a smoke path with the
Debug-only test service, a live path with the real microphone and an unreachable service,
and a screenshot walk in light and dark.

## Feedback service

The app talks to the analysis service in
`work/cadence-rebuild-20261204/CONTRACT.md` (`POST /v1/analyze`, `GET /v1/health`).
The default address is `http://127.0.0.1:8765`, which reaches a service on the Mac from the
simulator. On a phone, long-press the version line in Settings to open the developer screen
and enter the Mac's local address; only loopback and private IPv4 addresses are
accepted. When the service can't be reached the app says feedback is off and the child can
still record and play back; it never shows a made-up result.

## Layout

- `Sources/Analysis`: contract types, `AnalysisService` protocol, `HTTPAnalysisService`,
  `TryOutcome` (what an answer means), `PreviewAnalysisService` (Debug only, previews/tests).
  An on-device Core ML service can conform to `AnalysisService` later.
- `Sources/Flow`: `AppModel`, `TryController` (record → analyze), practice and sound-check
  models and their pure session rules, child-facing feedback copy.
- `Sources/Articulation`: layer 1 lips/jaw (ARKit blend shapes, per-child calibration,
  target-window comparison), layer 3 side-view diagrams, and the `AcousticGuide` seam for
  layer 2 (provided by `packages/cadence-acoustic-guide`).
- `Sources/Content`: the CMUdict word library (892 words, license kept), placement cues for
  all 24 sounds, visible lip targets, diagram placements.
- `Sources/Store`: one JSON document in Application Support; progress math.
- `Sources/UI`: native iOS 26 Liquid Glass design. `Theme.swift` (system colors plus one teal
  brand tint, SF Rounded), `Components/` (glass buttons and cards, the voice waveform, the
  hold-to-talk microphone), `Screens/` (paged first-run onboarding, a tab bar with Today,
  Sounds, Progress and Settings, and the full-screen sound check and practice).
- `Sources/Store/Preferences.swift`: device settings (hold to talk or tap, example voice and
  speed, saying results aloud). Erasing practice data leaves them alone.

Debug launch arguments: `-cadence-ui-test` (canned answers, silent recorder, in-memory
store), `-cadence-memory-store` with optional `-cadence-service-url <url>` (real recorder
and HTTP, nothing saved), `-CadenceFixtureAudio <wav>` with optional
`-CadencePracticeWord <word>` (a fixed WAV through the real HTTP service, for
`LiveServiceTests`), `-cadence-light` / `-cadence-dark`. UserDefaults arguments such as
`-cadence.holdToTalk NO` switch the microphone to tap to start and stop.
`-cadence-simulated-face` gives the practice mirror a moving stand-in face on the simulator,
which has no TrueDepth camera.

The deployment target is iOS 26 (Liquid Glass). Example words use the voice chosen in
Settings, or the most natural English voice installed; Premium voices are downloaded in the
Settings app under Accessibility › Read & Speak › Voices.

End to end against a running service:

```sh
TEST_RUNNER_CADENCE_LIVE_SERVICE=1 xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:CadenceUITests/LiveServiceTests test
```

Feedback follows contract v1.1: error verdicts may not name what was heard, so the app says
"Let's try the R again" and shows the placement tip; it spells out what was heard only when
the service names a validated pattern.
