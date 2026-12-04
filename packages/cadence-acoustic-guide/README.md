# CadenceAcousticGuide

Standalone Swift 6 package powering Cadence's **"Your sound"** layer: a live, on-device acoustic practice guide for children ages 6–12.

> **Important scope note:** This package measures acoustic properties of the child's voice in real time to give directional visual biofeedback during practice. It is **not** a pronunciation correctness judgment, speech score, or clinical diagnosis.

## Requirements

- Swift 6.0+ (strict concurrency enabled)
- iOS 18.0+ / macOS 15.0+
- System frameworks only: `Accelerate` (`vDSP`), `Synchronization`, `SwiftUI`, and optional `AVFAudio` (for the `AVAudioPCMBuffer` convenience overload). No third-party dependencies, no network calls, and no ML model weights.

## Package installation (local SwiftPM)

Add `packages/cadence-acoustic-guide` as a local Swift package dependency and link the `CadenceAcousticGuide` library product.

## Public API overview

### Core types
- `TargetSound` — `.r`, `.s`, `.sh`, `.th`
- `GuideDirection` — `.lower`, `.higher`, `.moreFocused`, `.softer`
- `GuideState` — `.inZone`, `.towardTarget(GuideDirection)`, `.notVoicedOrSilent`
- `FormantEstimate` — `f1Hz`, `f2Hz`, `f3Hz` and estimated pole bandwidths `b1Hz`, `b2Hz`, `b3Hz`
- `AcousticFrame` — timestamp, `targetSound`, `state`, `normalizedPosition` (`0...1` or `nil`), `targetBand` (`ClosedRange<Double>`), RMS/dBFS, voicing flags, smoothed & raw formants, smoothed & raw 2–10 kHz spectral centroid, smoothed spectral peak, and spectral peak prominence (dB)
- `AcousticCalibration` — optional per-child baseline open-vowel `/ɑ/` F3 (`vowelAF3Hz`)
- `AcousticThresholds` — configurable sound thresholds, age-6–12 scaling, and meter display ranges
- `AcousticGuideConfiguration` — combines sound, age, calibration, thresholds, framing (default 28 ms window / 10 ms hop), LPC settings, gating, and median + EMA smoothing

### Analyzer (`AcousticGuideAnalyzer`)
- `Sendable` class backed by `Synchronization.Mutex` — safe to feed synchronously from an audio tap while consuming updates on `@MainActor`.
- Ingestion:
  - `process(samples: [Float], sampleRate: Double) -> [AcousticFrame]`
  - `process(samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> [AcousticFrame]`
  - `process(buffer: AVAudioPCMBuffer) -> [AcousticFrame]` (when `AVFAudio` is available)
- Streaming:
  - `frames: AsyncStream<AcousticFrame>` or `makeFrameStream(bufferingPolicy:)`
  - `onFrame: (@Sendable (AcousticFrame) -> Void)?` callback
- Lifecycle & dynamic updates:
  - Mutable thread-safe properties: `configuration`, `targetSound`, `childAge`, `calibration`, `thresholds`
  - `reset()` between words/attempts; `finish()` to end active streams
- Calibration helper:
  - `AcousticGuideAnalyzer.estimateVowelAF3(samples:sampleRate:configuration:) -> AcousticCalibration?`

### SwiftUI view (`AcousticGuideMeter`)
- Paper-and-ink horizontal meter with a green target band, tomato active marker, kid-readable short cues (`AcousticGuideCopy`), Dynamic Type support, meaningful VoiceOver `accessibilityValue`, light/dark adaptation, and Reduced Motion support.
- No card container, no purple, no all-caps labels.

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

Before practicing `/r/`, you may optionally record ~1 second of the child sustaining "ah" (`/ɑ/`) and compute a personal F3 baseline:

```swift
if let calibration = AcousticGuideAnalyzer.estimateVowelAF3(samples: ahSamples, sampleRate: sampleRate) {
    analyzer.calibration = calibration
}
```

## DSP pipeline summary

1. **Framing**: 28 ms analysis frame, 10 ms hop (~100 Hz updates), accepting mono Float32 PCM at any sample rate (`>= 4 kHz`; 16 kHz and 44.1/48 kHz verified).
2. **RMS & silence gate**: `vDSP_rmsqv`, separate silence thresholds for voiced sonorants (`-46 dBFS`) and quieter fricatives (`-52 dBFS`).
3. **Vocal-tract formant path (`/r/`)**:
   - Anti-aliased Hamming-windowed sinc FIR low-pass filter (`vDSP_conv`) + `vDSP_vlint` downsampling to `min(sampleRate, 12 kHz)` so LPC focuses poles on vocal-tract formants consistently across 16 kHz, 44.1 kHz, and 48 kHz.
   - Pitch-range (`75–600 Hz`) normalized autocorrelation voicing gate combined with vocal-tract energy ratio (rejects silence and unvoiced fricatives).
   - Pre-emphasis (`y[n] = x[n] - 0.97 x[n - 1]`), Hamming window, Double-precision autocorrelation (`vDSP_dotprD`), Levinson-Durbin recursion with rate-adapted LPC order (`12` at 12 kHz, clamped `10...16`), and Aberth-Ehrlich complex polynomial root extraction to separate close F2/F3 poles during `/r/`.
4. **Fricative spectral path (`/s/`, `/sh/`, `/th/`)**:
   - Native-rate Hann-windowed real FFT (`vDSP_fft_zrip`) over `[2 kHz, min(10 kHz, 0.49 * fs)]`.
   - Power-weighted spectral centroid, 400 Hz smoothed spectral peak frequency with parabolic sub-bin interpolation, and spectral peak prominence (dB above geometric-mean spectral floor across `[1.5 kHz, highHz]`) to separate focused sibilants (`/s/`, `/ʃ/`) from flat, diffuse non-sibilant fricatives (`/θ/`).
5. **Smoothing**: 5-frame (50 ms) running median filter followed by an EMA (`alpha = 0.35`), with 2-frame voiced dropout bridging and automatic reset after 200 ms of silence.

## Acoustic thresholds and sources

All thresholds live in `AcousticThresholds` and can be adjusted per app build or child profile.

| Sound | Cue tracked | Default target band | Rationale & sources |
| --- | --- | --- | --- |
| `/r/` | Third formant (`F3`) lowering | `1,400 Hz` up to age-scaled ceiling: `2,800 Hz` (age 6) → `2,450 Hz` (age 12); or `0.79 × vowel /ɑ/ F3` (clamped `1,900–3,100 Hz`) when calibrated | Lowered F3 (and narrow F3–F2) is the primary acoustic correlate of American English `/ɹ/`. School-age children have shorter vocal tracts whose open-vowel `/ɑ/` F3 declines from ~3,550 Hz at age 6 to ~3,050 Hz at age 12 (Lee, Potamianos, & Narayanan, 1999, *JASA* 105(3):1455–1468). Accurate child `/ɹ/` productions typically fall below ~2.5–2.8 kHz, whereas derhoticized or `/w/`-like productions remain above ~3.0 kHz (Flipsen et al., 2001, *JSLHR* 44(5):1085–1104; McAllister Byun & Hitchcock, 2012; McAllister et al., 2023, *staRt* visual-acoustic biofeedback tutorial, PMC10023147). Per-child normalization against the child's own neutral/open vowel follows the staRt clinical approach. |
| `/s/` | 2–10 kHz spectral centroid + peak prominence | `6,000–9,000 Hz` (capped at Nyquist) and prominence `>= 6.0 dB` | Voiceless alveolar `/s/` has a short anterior cavity producing high-frequency, narrow-band spectral energy (~6–9 kHz in children; Nissen & Fox, 2005, *JASA* 118(4):2570–2578; Jongman, Wayland, & Wong, 2000, *JASA* 108(3):1252–1263). Requiring `>= 6 dB` peak prominence prevents flat, diffuse `/θ/`-like interdental productions from falsely entering the `/s/` target band. |
| `/sh/` (`/ʃ/`) | 2–10 kHz spectral centroid + peak prominence | `3,000–5,000 Hz` and prominence `>= 6.0 dB` | Postalveolar `/ʃ/` has a longer sublingual/anterior cavity than `/s/`, shifting the spectral peak and centroid sharply downward into ~3–5 kHz in children (Nissen & Fox, 2005; Jongman et al., 2000). |
| `/th/` (`/θ/`) | Spectral peak prominence across 1.5–10 kHz | Prominence `<= 5.5 dB` | Dental `/θ/` lacks a resonant front cavity and exhibits a flat, diffuse spectrum with low peak prominence compared to sibilants `/s/` and `/ʃ/` (Jongman et al., 2000). |

LPC order selection, pre-emphasis, and root-based formant extraction follow Markel & Gray (1976), *Linear Prediction of Speech*, adapted for children's shorter vocal tracts (Praat child formant ceiling ~5.5–6.0 kHz, LPC order 12 at 12 kHz).

## Known limitations

1. **Formant tracking on children's high-pitched voices is inherently error-prone.** Children ages 6–12 often speak with fundamental frequencies (`F0`) between 200 and 380 Hz. Wide harmonic spacing can cause LPC poles to lock onto harmonics, swap F2 and F3, or mis-track F4 as F3—especially in breathy, nasalized, whispered, or very quiet speech.
2. **Coarticulation and non-target segments.** Because the live guide has no forced phone aligner while the child is still speaking, surrounding vowels and consonants in a whole word will move the marker continuously. The meter is intended for sustained sounds or watching movement during the target portion of a word, not scoring an utterance.
3. **Sample-rate ceiling for `/s/`.** Feeding 16 kHz audio caps Nyquist at 8 kHz, truncating upper `/s/` energy between 8 and 10 kHz. Prefer the native 44.1 kHz or 48 kHz `AVAudioEngine` input format whenever available.
4. **Microphone, room noise, and iOS audio processing.** Reverberation, background noise (fans, siblings, TV), holding the phone far away, or enabling voice-processing noise suppression / AGC can distort spectral tilt, fricative prominence, and F3 stability.
5. **Not a clinical assessment.** Thresholds are starting points derived from published group norms and have not yet been validated on a separately consented SLP-labeled child dataset. Never present `.inZone` or `.towardTarget` as "correct" or "incorrect".

## Running tests

```sh
cd packages/cadence-acoustic-guide
swift test
```
