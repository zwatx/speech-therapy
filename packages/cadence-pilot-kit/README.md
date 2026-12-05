# CadencePilotKit

An adult-run recording kit for the Cadence S/Z pilot study. An SLP or parent sets up a visit, the child says S and Z words, and the kit exports a `cadence-pilot-export/1` bundle for offline rating. The contract is `work/cadence-rebuild-20261204/pilot/PILOT-SCHEMA.md`.

The kit never judges speech. After every try the child sees neutral encouragement only ("Got it! Say it again."). It makes no network calls, never uses the camera, and keeps audio on the phone until an adult exports it.

SwiftUI, Swift 6 language mode, iOS 18+, no dependencies. macOS 15 is listed only so `swift test` runs on a Mac.

## Presenting it from the app

```swift
import CadencePilotKit

.fullScreenCover(isPresented: $showPilot) {
  PilotKitView(configuration: PilotKitConfiguration(
    wordListURL: Bundle.main.url(forResource: "wordlist", withExtension: "json"),  // the frozen list
    consentURL: Bundle.main.url(forResource: "strings", withExtension: "json"),
    approvedBuild: studyRelease.build,
    approvedConsentVersion: studyRelease.consentVersion
  )) { result in
    showPilot = false   // .closed, .savedForLater(id) or .exported(id, deleted:)
  }
}
```

Supply the study lead’s frozen release values for `studyRelease`. Microphone mode checks the word-list digest, app build, consent version and draft flag before setup. For rehearsal use `audio: .synthetic([.speech])` and a separate temporary store. Synthetic visits export the build marker `synthetic` and suppress prompt speech and audio announcements.

- **Gate it for adults.** Put it behind a "Research pilot" switch in Settings, or a two-second long press on a settings row, as `Example/App/ExampleApp.swift` does. Never put it on a child-facing screen.
- **Microphone.** The host app needs `NSMicrophoneUsageDescription` (Cadence has one). The kit asks for permission at the mic check.
- **Present it full screen.** The kit draws its own bars. During the words it keeps the screen awake; when the app is backgrounded it stops recording and saves.
- **Configuration.** `appBuild` and `deviceModel` default to the bundle version and hardware identifier (for example `iPhone17,1`). `storeRoot` defaults to `Application Support/CadencePilot`. `audio: .synthetic(...)` and `share: .custom(...)` exist for demos and UI tests only.

## Flow

1. **Start.** Lists visits still on the phone (unfinished, ready to export, or exported but not deleted). An adult can resume or delete them.
2. **Setup.** The adult types the participant code, or taps New code (`P-` plus 4 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`). They choose visit 1 or 2, the natural or enriched group, age 6–12, SLP or parent, and whether to include the bonus (anchor) words. There are no names or birthdates. The same code and visit cannot be started twice on one phone.
3. **Parent consent.** The wording comes from the protocol team's `strings.json`. While it has `"draft": true`, the review notice shows in tomato. "I agree" records `parent_consent_version`. Nothing is stored before this step.
4. **Child assent.** The adult reads the kid-friendly text aloud. "No, stop" (confirmed) saves a refusal: `child_assent: false`, all four blocks `refused`, no audio. The refusal can then be exported so the study counts it.
5. **Mic check.** Three seconds of "ahh", reported as too quiet, sounds good, or too loud. The adult can check again or continue anyway.
6. **Words.** Four blocks. Each shows the word large in serif, with the target letters in tomato, and asks for 4 tries. "Hear it" (on-device system voice) works only before the first try. Tap to record: a take stops after 0.8 s of silence or at 5 s, and tapping again cancels and discards the partial take. An unusable take (no speech, or clipped) is kept as `retry_unusable` and asked again. The Adult menu offers: skip this try, child doesn't want this word (`refused`), save and finish later, and end the visit. Declining a word pauses the session until the adult confirms the child wants to continue or ends the visit.
7. **Checks.** These are adult scripted.
   - Two wrong-word trials: the guard word is shown and the adult asks for *moon*, then *bed*.
   - A two-second quiet-room recording.
   - One clap.
   - Each guard has one exposure slot. Its first finished capture is retained, including a quiet or clipped wrong-word capture marked `retry_unusable`. No guard can be re-recorded or skipped after capture. A skipped, uncaptured guard has a null file.
8. **Bonus words.** Four anchor words, said once each (optional).
9. **Finish.** Shows a summary and an optional notes field (no identifying info), then Export. After the share sheet reports success, the kit offers "Delete this visit from the phone".

## Data and export

- **Storage.** `Application Support/CadencePilot/visits/<folder>/visit.json` plus `audio/<id>.wav`.
  - The folder is excluded from backup.
  - Every file is written with `completeUnlessOpen` data protection.
  - `visit.json` holds the manifest as it will be exported, plus the current step, so a visit resumes exactly where it stopped.
- **Export.** `exports/cadence-pilot-<code>-v<visit>-<YYYYMMDD>/` holds `manifest.json` and `audio/*.wav`, and is zipped alongside it.
  - WAVs are 16 kHz mono PCM16 with a 44-byte header. Capture runs in measurement mode, so there is no automatic gain or noise suppression, and the audio is resampled only.
  - The zip is uncompressed (stored).
  - Manifest keys are written in the schema's order.
- **Accounting.** Every slot starts in the state it is exported with if the visit ends before reaching it:
  - blocks and anchors start `incomplete` with no attempts;
  - guards start `skipped` with `file: null`.

  A block is `complete` only with 4 recorded tries (1 for an anchor). A skipped try is an attempt with `file: null` and `duration_s: null`. Unusable tries keep their audio.
- **Plan choice.** Visit-plan pairs are the `plan_id`s that have both a visit 1 and a visit 2 entry. A child gets pair `sorted(pairIDs)[FNV-1a-64(code) % count]`, so the choice depends only on the code. Both visits use the same pair, so no word repeats for that child. The pair is recorded as `visit_plan_id`.
- **Anchors.** With 8 or more `anchor_words`, visit 1 uses the first four and visit 2 the next four. Otherwise both visits use the first four.
- **Guards.** `G1` and `G2` are `wrong_word` trials using `guard_words[0]` and `guard_words[1]`, with `spoken_word` set to `moon` and `bed`. `G3` is `quiet_room` and `G4` is `clap`; both prompt the guard words and have `spoken_word: null`.

## Resources

- `Resources/sample-wordlist.json` is a small sample, `list_id` `SAMPLE-not-for-pilot`. It is used only when no `wordListURL` is given, so real visits must pass the frozen `pilot/wordlist.json`.
- `Resources/consent-strings.json` is a copy of `pilot/consent/strings.json` (DRAFT). A unit test fails if the two drift apart.

## Checks

```sh
swift test                                    # includes the two-visit frozen-list export and planner check
xcodebuild -scheme CadencePilotKit -destination 'generic/platform=iOS Simulator' build
cd Example && xcodegen generate && \
  TEST_RUNNER_PILOT_SCREENS_DIR=<dir> xcodebuild test -project CadencePilotKitExample.xcodeproj \
  -scheme PilotKitExample -destination 'platform=iOS Simulator,name=iPhone 17'
```

- The end-to-end test runs a whole synthetic visit through the store and export. It then checks the bundle three ways:
  - an independent validator written in the test;
  - `unzip`;
  - the protocol team's `research/cadence_model/pilot_schema.py`, when it is present.
- The UI test walks every screen with synthetic audio and writes screenshots.
- The quality and endpoint thresholds in `AudioChecks` are recording heuristics. They have not been validated on children's speech.
