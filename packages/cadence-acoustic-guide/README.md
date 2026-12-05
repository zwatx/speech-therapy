# CadenceAcousticGuide

Standalone Swift 6 package for Cadence's "Your sound" layer: a live, on-device acoustic practice guide for children ages 6–12.

> **Scope note:** This package measures acoustic properties of a child's voice in real time and shows them as directional visual feedback during practice. It is not a pronunciation judgment, a speech score, or a clinical diagnosis.

## Requirements

- Swift 6.0+ (strict concurrency enabled), iOS 18.0+ / macOS 15.0+
- System frameworks only: `Accelerate` (`vDSP`), `Synchronization`, `SwiftUI`, and optional `AVFAudio` (for `AVAudioPCMBuffer`). No third-party dependencies, network calls, or ML weights.

## Installation

Add `packages/cadence-acoustic-guide` as a local Swift package dependency and link `CadenceAcousticGuide`.

## Public API

### Core types

- `TargetSound` — `.r`, `.s`, `.sh`, `.th`
- `GuideDirection` — `.lower`, `.higher`, `.moreFocused`, `.softer`
- `GuideState` — `.inZone`, `.towardTarget(GuideDirection)`, `.notVoicedOrSilent`
- `FormantEstimate` — `f1Hz`, `f2Hz`, `f3Hz` and pole bandwidths `b1Hz`, `b2Hz`, `b3Hz`
- `AcousticFrame` — timestamp, `targetSound`, `state`, `normalizedPosition` (`0...1` or `nil`), `targetBand`, RMS/dBFS, voicing flags, smoothed/raw formants, smoothed/raw 2–10 kHz spectral centroid, smoothed spectral peak, and spectral peak prominence (dB)
- `AcousticCalibration` — optional per-child open-vowel `/ɑ/` F3 baseline (`vowelAF3Hz`)
- `AcousticThresholds` — sound thresholds, age-6–12 scaling, and meter ranges
- `AcousticGuideConfiguration` — sound, age, calibration, thresholds, framing (default 28 ms window / 10 ms hop), LPC settings, gating, and median + EMA smoothing

### Analyzer (`AcousticGuideAnalyzer`)

`Sendable` class backed by `Synchronization.Mutex`; feed audio synchronously from an audio tap while consuming updates on `@MainActor`.

- **Ingestion:** `process(samples: [Float], sampleRate:)`, `process(samples: UnsafeBufferPointer<Float>, sampleRate:)`, and `process(buffer: AVAudioPCMBuffer)` (when `AVFAudio` is available)
- **Streaming:** `frames: AsyncStream<AcousticFrame>` or `makeFrameStream(bufferingPolicy:)`. For a callback instead, pass `onFrame` to `init(configuration:onFrame:)` or call `setOnFrame(_:)`; there is no public `onFrame` property.
- **Lifecycle:** thread-safe properties (`configuration`, `targetSound`, `childAge`, `calibration`, `thresholds`), `reset()` between tries, `finish()` to end streams
- **Calibration:** `AcousticGuideAnalyzer.estimateVowelAF3(samples:sampleRate:configuration:) -> AcousticCalibration?`

### SwiftUI view (`AcousticGuideMeter`)

Horizontal paper-and-ink meter with a green target band, tomato active marker, short cues (`AcousticGuideCopy`), Dynamic Type, VoiceOver `accessibilityValue`, light/dark mode, and Reduce Motion. No card container, no purple, and no all-caps labels.

## Feeding buffers from `AVAudioEngine`

```swift
import AVFAudio
import CadenceAcousticGuide
import SwiftUI

@MainActor
@Observable
final class LiveAcousticGuideController {
    let analyzer: AcousticGuideAnalyzer
    var latestFrame: AcousticFrame?

    private let engine = AVAudioEngine()
    private var streamTask: Task<Void, Never>?

    init(targetSound: TargetSound, childAge: Double, calibration: AcousticCalibration? = nil) {
        self.analyzer = AcousticGuideAnalyzer(
            configuration: AcousticGuideConfiguration(
                targetSound: targetSound,
                childAge: childAge,
                calibration: calibration
            )
        )
    }

    func start() throws {
        analyzer.reset()

        // 1. Consume smoothed AcousticFrames on the MainActor
        let stream = analyzer.makeFrameStream(bufferingPolicy: .bufferingNewest(8))
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            for await frame in stream {
                self?.latestFrame = frame
            }
        }

        // 2. Tap the hardware input format directly (44.1 / 48 kHz preferred for /s/ 6–9 kHz)
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        let analyzerRef = analyzer

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            // Safe to call synchronously on the audio tap thread; handles any sample rate.
            _ = analyzerRef.process(buffer: buffer)
        }

        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        streamTask?.cancel()
        streamTask = nil
    }
}

struct PracticeSoundGuideRow: View {
    let controller: LiveAcousticGuideController

    var body: some View {
        AcousticGuideMeter(
            targetSound: controller.analyzer.targetSound,
            frame: controller.latestFrame
        )
    }
}
```

### Optional per-child `/ɑ/` calibration

Record ~1 second of the child sustaining "ah" (`/ɑ/`) before practicing `/r/` to set a personal F3 baseline:

```swift
if let calibration = AcousticGuideAnalyzer.estimateVowelAF3(samples: ahSamples, sampleRate: sampleRate) {
    analyzer.calibration = calibration
}
```

## DSP pipeline

1. **Framing.** 28 ms window, 10 ms hop (~100 Hz), mono Float32 PCM at any sample rate `>= 4 kHz` (16 kHz and 44.1/48 kHz verified).
2. **RMS and silence gate.** `vDSP_rmsqv` with thresholds of `-46 dBFS` for voiced sonorants and `-52 dBFS` for quieter fricatives.
3. **Formant path (`/r/`).**
   - Anti-aliased Hamming-windowed sinc FIR low-pass (`vDSP_conv`) + `vDSP_vlint` downsampling to `min(sampleRate, 12 kHz)` across 16, 44.1, and 48 kHz inputs.
   - Pitch-range (`75–600 Hz`) normalized autocorrelation voicing gate plus vocal-tract energy ratio to reject silence and unvoiced fricatives.
   - Pre-emphasis (`y[n] = x[n] - 0.97 x[n - 1]`), Hamming window, Double-precision autocorrelation (`vDSP_dotprD`), Levinson-Durbin recursion with rate-adapted LPC order (`12` at 12 kHz, clamped `10...16`), and Aberth-Ehrlich complex root extraction to separate close F2/F3 poles.
4. **Fricative path (`/s/`, `/sh/`, `/th/`).**
   - Native-rate Hann-windowed real FFT (`vDSP_fft_zrip`) over `[2 kHz, min(10 kHz, 0.49 * fs)]`.
   - Power-weighted spectral centroid, 400 Hz smoothed spectral peak with parabolic sub-bin interpolation, and peak prominence (dB above geometric-mean floor across `[1.5 kHz, highHz]`) to separate sibilants (`/s/`, `/ʃ/`) from flat non-sibilants (`/θ/`).
5. **Smoothing.** 5-frame (50 ms) running median plus EMA (`alpha = 0.35`), 2-frame voiced dropout bridging, and reset after 200 ms of silence.

## Acoustic thresholds and sources

Defaults live in `AcousticThresholds` and can be adjusted per build or child profile.

| Sound | Cue tracked | Default target band | Rationale and sources |
| --- | --- | --- | --- |
| `/r/` | Third formant (`F3`) lowering | `1,400 Hz` up to `2,800 Hz` (age 6) → `2,450 Hz` (age 12); or `0.79 × vowel /ɑ/ F3` (clamped `1,900–3,100 Hz`) when calibrated | Lowered F3 (and narrow F3–F2) is the main acoustic cue for American English `/ɹ/`. Children's open-vowel `/ɑ/` F3 declines from ~3,550 Hz at age 6 to ~3,050 Hz at age 12 (Lee, Potamianos, & Narayanan, 1999, *JASA* 105(3):1455–1468). Accurate child `/ɹ/` generally falls below ~2.5–2.8 kHz while derhoticized or `/w/`-like productions stay above ~3.0 kHz (Flipsen et al., 2001, *JSLHR* 44(5):1085–1104; McAllister Byun & Hitchcock, 2012; McAllister et al., 2023, *staRt*, PMC10023147). Per-child vowel normalization follows staRt. |
| `/s/` | 2–10 kHz centroid + peak prominence | `6,000–9,000 Hz` (capped at Nyquist), prominence `>= 6.0 dB` | Alveolar `/s/` has a short front cavity with narrow-band high-frequency energy (~6–9 kHz in children; Nissen & Fox, 2005, *JASA* 118(4):2570–2578; Jongman, Wayland, & Wong, 2000, *JASA* 108(3):1252–1263). Requiring `>= 6 dB` prominence excludes flat `/θ/`-like spectra. |
| `/sh/` (`/ʃ/`) | 2–10 kHz centroid + peak prominence | `3,000–5,000 Hz`, prominence `>= 6.0 dB` | Postalveolar `/ʃ/` has a longer front cavity than `/s/`, shifting energy down to ~3–5 kHz in children (Nissen & Fox, 2005; Jongman et al., 2000). |
| `/th/` (`/θ/`) | Peak prominence (1.5–10 kHz) | Prominence `<= 5.5 dB` | Dental `/θ/` lacks a resonant front cavity and shows a flat, diffuse spectrum with low peak prominence (Jongman et al., 2000). |

LPC order, pre-emphasis, and root extraction follow Markel & Gray (1976), *Linear Prediction of Speech*, adapted for children's vocal tracts (Praat child ceiling ~5.5–6.0 kHz, LPC order 12 at 12 kHz).

## Known limitations

1. **High-pitched child voices.** Ages 6–12 often have `F0` of 200–380 Hz; wide harmonic spacing can cause LPC poles to lock onto harmonics, swap F2/F3, or track F4 as F3, especially in breathy, nasalized, whispered, or quiet speech.
2. **Coarticulation.** With no forced aligner during live speech, neighboring sounds move the marker continuously. Use the meter for sustained sounds or movement during the target segment, not whole-word scoring.
3. **Sample-rate ceiling for `/s/`.** 16 kHz audio caps Nyquist at 8 kHz, which cuts off `/s/` energy between 8 and 10 kHz. Prefer the native 44.1 or 48 kHz input when it is available.
4. **Room acoustics and audio processing.** Reverberation, background noise (fans, siblings, TV), distance from the mic, or noise suppression/AGC can distort spectral tilt, prominence, and F3 stability.
5. **Not a clinical assessment.** Thresholds come from published group norms and have not been validated on a separately consented, SLP-labeled child dataset. Never present `.inZone` or `.towardTarget` as "correct" or "incorrect".

## Running tests

```sh
cd packages/cadence-acoustic-guide
swift test
```
