# CadencePilotKit

An adult-run recording kit for the Cadence S/Z pilot study. An SLP or parent sets up a visit, the child says S and Z words, and the kit exports a `cadence-pilot-export/1` bundle for offline rating. The schema is `work/cadence-rebuild-20261204/pilot/PILOT-SCHEMA.md`.

The kit never judges speech. After every try the child sees neutral encouragement only ("Got it! Say it again."). It makes no network calls, never uses the camera, and keeps audio on the phone until an adult exports it.

SwiftUI, Swift 6 language mode, iOS 18+, no external dependencies. macOS 15 is listed only so `swift test` runs on a Mac.

## Presenting it from an app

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

Pass the study lead's frozen release values for `studyRelease`. Before setup, microphone mode verifies the word-list digest, app build, consent version, and draft flag. For rehearsal, use `audio: .synthetic([.speech])` with a temporary store; synthetic visits export `app_build: "synthetic"` and suppress prompt speech and audio announcements.

- **Adult gate.** Put entry behind a Settings switch or two-second long press (see [`Example/App/ExampleApp.swift`](Example/App/ExampleApp.swift)), never on a child-facing screen.
- **Microphone.** Declare `NSMicrophoneUsageDescription` in your host app (Cadence already does). Permission is requested at the mic check.
- **Full screen.** Draws its own navigation bars, keeps the screen awake during words, and stops recording and saves when backgrounded.
- **Defaults.** `appBuild` and `deviceModel` default to the bundle version and hardware ID (e.g., `iPhone17,1`); `storeRoot` defaults to `Application Support/CadencePilot`. `audio: .synthetic(...)` and `share: .custom(...)` are for demos and UI tests only.

## Visit flow

1. **Start.** Lists visits still on the phone (unfinished, ready to export, or exported and not yet deleted) to resume or delete.
2. **Setup.** Enter a participant code or tap New code (`P-` + 4 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`). Choose visit 1 or 2, the natural or enriched group, age 6–12, SLP or parent, and whether to include the bonus (anchor) words. Setup asks for no names or birthdays. The same code and visit cannot be started twice on one phone.
3. **Parent consent.** Loads text from `strings.json`, showing a tomato review notice while `"draft": true`. Tapping "I agree" records `parent_consent_version`. Nothing is saved beforehand.
4. **Child assent.** The adult reads the text aloud. Confirming "No, stop" saves a refusal (`child_assent: false`, all four blocks `refused`, no audio) so it can be exported and counted.
5. **Mic check.** Three seconds of "ahh", reported as too quiet, sounds good, or too loud; recheck or continue.
6. **Words.** Four blocks showing each word in large serif with target letters in tomato for 4 tries. "Hear it" (system voice) works only before try 1. Tap to record: stops after 0.8 s of silence or at 5 s; tapping again cancels and discards the partial take. Unusable takes (no speech or clipped) are kept as `retry_unusable` and re-asked. The Adult menu lets you skip a try, mark a word `refused`, save for later, or end the visit. Declining a word pauses until the adult confirms continuing or ends the visit.
7. **Checks.** Adult-scripted guard trials:
   - Two wrong-word trials: guard word shown while the adult asks for *moon*, then *bed*.
   - A 2 s quiet-room recording.
   - One clap.
   - Each guard has one exposure slot; its first finished capture is kept (including a quiet or clipped wrong-word take marked `retry_unusable`) and cannot be re-recorded or skipped afterward. A skipped, uncaptured guard has a null file.
8. **Bonus words.** Four optional anchor words, said once each.
9. **Finish.** Shows a summary, optional notes (no identifying info), and Export. After share-sheet confirmation, offers "Delete this visit from the phone".

## Data and export

- **Storage.** `Application Support/CadencePilot/visits/<folder>/visit.json` and `audio/<id>.wav`, excluded from backup with `completeUnlessOpen` protection. `visit.json` stores the manifest plus the current step for exact resume.
- **Export.** `exports/cadence-pilot-<code>-v<visit>-<YYYYMMDD>/` holds `manifest.json` (keys in schema order) and `audio/*.wav`, alongside an uncompressed `.zip`. WAVs are 16 kHz mono PCM16 (44-byte header), captured in measurement mode (no AGC or noise suppression, resampled only).
- **Slot accounting.** Slots initialize to their early-exit export states: blocks and anchors start `incomplete` with no attempts; guards start `skipped` with `file: null`. A block is `complete` only with 4 recorded tries (1 for an anchor). Skipped tries store `file: null` and `duration_s: null`; unusable tries keep their audio.
- **Plan assignment.** Visit-plan pairs are `plan_id`s with both visit 1 and visit 2 entries. Each child gets `sorted(pairIDs)[FNV-1a-64(code) % count]` (`visit_plan_id`), so both visits share a pair and no word repeats.
- **Anchors.** With 8+ `anchor_words`, visit 1 uses the first four and visit 2 the next four; otherwise both use the first four.
- **Guards.** `G1`/`G2` are `wrong_word` trials on `guard_words[0]`/`guard_words[1]` (`spoken_word` `moon`/`bed`). `G3` (`quiet_room`) and `G4` (`clap`) prompt the guard words with `spoken_word: null`.

## Resources

- `Resources/sample-wordlist.json`: a small sample list (`list_id` `SAMPLE-not-for-pilot`), used only when no `wordListURL` is given. Real visits must pass the frozen `pilot/wordlist.json`.
- `Resources/consent-strings.json`: draft copy of `pilot/consent/strings.json`; a unit test catches drift.

## Checks

```sh
swift test                                    # includes the two-visit frozen-list export and planner check
xcodebuild -scheme CadencePilotKit -destination 'generic/platform=iOS Simulator' build
cd Example && xcodegen generate && \
  TEST_RUNNER_PILOT_SCREENS_DIR=<dir> xcodebuild test -project CadencePilotKitExample.xcodeproj \
  -scheme PilotKitExample -destination 'platform=iOS Simulator,name=iPhone 17'
```

The end-to-end test runs a synthetic visit through storage and export, then validates the bundle with an in-test validator, `unzip`, and `research/cadence_model/pilot_schema.py` when present. The UI test walks every screen with synthetic audio and saves screenshots.

The quality and endpoint thresholds in `AudioChecks` are recording heuristics not yet validated on children's speech.
