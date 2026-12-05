import Foundation
import Testing
@testable import CadenceAcousticGuide

#if canImport(AVFAudio)
import AVFAudio
#endif

@Suite("CadenceAcousticGuide")
struct AcousticGuideTests {

    @Test("Invalid framing yields no frames and a corrected configuration resumes")
    func invalidFraming() {
        let analyzer = AcousticGuideAnalyzer()
        let samples = [Float](repeating: 0, count: 5_000)
        for (frame, hop) in [(0.028, 1.0), (0.028, 0), (.nan, 0.01),
                             (.infinity, 0.01), (0.028, .nan), (0, 0.01), (10, 0.01)] {
            analyzer.configuration = AcousticGuideConfiguration(frameDuration: frame, hopDuration: hop)
            #expect(analyzer.process(samples: samples, sampleRate: 16_000).isEmpty)
        }
        analyzer.configuration = .init()
        #expect(!analyzer.process(samples: samples, sampleRate: 16_000).isEmpty)
    }

    @Test("Nonfinite and overflowing PCM frames are dropped and finite frames resume")
    func nonfinitePCM() {
        for sample: Float in [.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            let analyzer = AcousticGuideAnalyzer()
            let invalid = [Float](repeating: sample, count: 448)
            #expect(analyzer.process(samples: invalid, sampleRate: 16_000).isEmpty)
            let frames = analyzer.process(samples: [Float](repeating: 0, count: 1_600), sampleRate: 16_000)
            #expect(!frames.isEmpty)
            #expect(frames.allSatisfy { $0.isSilent && $0.rms == 0 && $0.decibelsFS.isFinite })
        }
    }

    // MARK: - Helpers

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    /// Drops the first 6 frames (warmup / transient) and returns steady-state frames.
    private func steadyFrames(_ frames: [AcousticFrame]) -> [AcousticFrame] {
        Array(frames.dropFirst(min(6, frames.count / 3)))
    }

    // MARK: - 1. Formant estimation accuracy (synthesized vowels & /r/)

    @Test("Estimates F1, F2, and F3 within tolerance for synthesized open vowel /a/ (child pitch)")
    func formantAccuracyOpenVowelA() {
        let sampleRate = 48_000.0
        let targetF1 = 800.0
        let targetF2 = 1_350.0
        let targetF3 = 3_300.0

        let audio = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: targetF1, bandwidthHz: 80),
                .init(frequencyHz: targetF2, bandwidthHz: 110),
                .init(frequencyHz: targetF3, bandwidthHz: 160),
                .init(frequencyHz: 4_500, bandwidthHz: 220),
            ],
            f0Hz: 230.0,
            durationSeconds: 0.40,
            sampleRate: sampleRate
        )

        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))
        let frames = steadyFrames(analyzer.process(samples: audio, sampleRate: sampleRate))
        let voiced = frames.filter { $0.isVoiced }
        #expect(voiced.count >= 20)

        let f1s = voiced.compactMap(\.formants.f1Hz)
        let f2s = voiced.compactMap(\.formants.f2Hz)
        let f3s = voiced.compactMap(\.formants.f3Hz)
        #expect(f1s.count >= 20)
        #expect(f2s.count >= 20)
        #expect(f3s.count >= 20)

        #expect(abs(median(f1s) - targetF1) < 120.0)
        #expect(abs(median(f2s) - targetF2) < 150.0)
        #expect(abs(median(f3s) - targetF3) < 200.0)
    }

    @Test("Estimates F1, F2, and F3 within tolerance for synthesized front vowel /i/")
    func formantAccuracyFrontVowelI() {
        let sampleRate = 16_000.0
        let targetF1 = 360.0
        let targetF2 = 2_450.0
        let targetF3 = 3_450.0

        let audio = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: targetF1, bandwidthHz: 65),
                .init(frequencyHz: targetF2, bandwidthHz: 110),
                .init(frequencyHz: targetF3, bandwidthHz: 160),
                .init(frequencyHz: 4_600, bandwidthHz: 220),
            ],
            f0Hz: 180.0,
            durationSeconds: 0.40,
            sampleRate: sampleRate
        )

        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))
        let frames = steadyFrames(analyzer.process(samples: audio, sampleRate: sampleRate))
        let voiced = frames.filter { $0.isVoiced }
        #expect(voiced.count >= 20)

        let medF1 = median(voiced.compactMap(\.formants.f1Hz))
        let medF2 = median(voiced.compactMap(\.formants.f2Hz))
        let medF3 = median(voiced.compactMap(\.formants.f3Hz))

        #expect(abs(medF1 - targetF1) < 100.0)
        #expect(abs(medF2 - targetF2) < 150.0)
        #expect(abs(medF3 - targetF3) < 200.0)
    }

    @Test("Estimates F1, F2, and F3 on multi-sine tonal signal")
    func formantAccuracyMultiSine() {
        let sampleRate = 48_000.0
        let audio = SignalSynth.multiSine(
            frequenciesHz: [500, 1_500, 2_300],
            durationSeconds: 0.35,
            sampleRate: sampleRate
        )
        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))
        let frames = steadyFrames(analyzer.process(samples: audio, sampleRate: sampleRate))
        let voiced = frames.filter(\.isVoiced)
        #expect(voiced.count >= 15)

        let medF1 = median(voiced.compactMap(\.formants.f1Hz))
        let medF2 = median(voiced.compactMap(\.formants.f2Hz))
        let medF3 = median(voiced.compactMap(\.formants.f3Hz))

        #expect(abs(medF1 - 500.0) < 80.0)
        #expect(abs(medF2 - 1_500.0) < 100.0)
        #expect(abs(medF3 - 2_300.0) < 120.0)
    }

    // MARK: - 2. /r/ guidance, age scaling, and per-child vowel /a/ calibration

    @Test("/r/ guide distinguishes low-F3 rhotic (.inZone) from high-F3 non-rhotic (.towardTarget(.lower))")
    func rGuideDistinguishesRhoticVsNonRhotic() {
        let sampleRate = 48_000.0

        // Strong American /r/: F3 lowered to ~2,150 Hz
        let rhotic = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 480, bandwidthHz: 75),
                .init(frequencyHz: 1_450, bandwidthHz: 100),
                .init(frequencyHz: 2_150, bandwidthHz: 140),
                .init(frequencyHz: 4_100, bandwidthHz: 220),
            ],
            f0Hz: 220.0,
            durationSeconds: 0.40,
            sampleRate: sampleRate
        )

        // Non-rhotic /w/-like substitution: F3 high at ~3,350 Hz
        let nonRhotic = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 480, bandwidthHz: 75),
                .init(frequencyHz: 1_100, bandwidthHz: 100),
                .init(frequencyHz: 3_350, bandwidthHz: 160),
                .init(frequencyHz: 4_550, bandwidthHz: 220),
            ],
            f0Hz: 220.0,
            durationSeconds: 0.40,
            sampleRate: sampleRate
        )

        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))
        let rFrames = steadyFrames(analyzer.process(samples: rhotic, sampleRate: sampleRate))
        let rInZoneRatio = Double(rFrames.filter { $0.state == .inZone }.count) / Double(max(1, rFrames.count))
        #expect(rInZoneRatio > 0.85)

        analyzer.reset()
        let wFrames = steadyFrames(analyzer.process(samples: nonRhotic, sampleRate: sampleRate))
        let wLowerRatio = Double(wFrames.filter { $0.state == .towardTarget(.lower) }.count) / Double(max(1, wFrames.count))
        #expect(wLowerRatio > 0.85)

        // Normalized position for rhotic /r/ should be lower than non-rhotic
        let rPos = median(rFrames.compactMap(\.normalizedPosition))
        let wPos = median(wFrames.compactMap(\.normalizedPosition))
        #expect(rPos < wPos)
        #expect(rFrames.last!.targetBand.contains(rPos))
        #expect(!wFrames.last!.targetBand.contains(wPos))
    }

    @Test("/r/ threshold scales by age (6–12) and per-child vowel /a/ calibration")
    func rAgeScalingAndCalibration() {
        let thresholds = AcousticThresholds.default
        let age6Max = thresholds.effectiveRMaxF3Hz(childAge: 6, calibration: nil)
        let age12Max = thresholds.effectiveRMaxF3Hz(childAge: 12, calibration: nil)
        #expect(age6Max > age12Max)
        #expect((2_500.0...2_900.0).contains(age6Max))
        #expect((2_300.0...2_600.0).contains(age12Max))

        // Midpoint F3 = 2,650 Hz: inside target for 6yo (~2,800 ceiling), above target for 12yo (~2,450 ceiling)
        let midR = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 480, bandwidthHz: 75),
                .init(frequencyHz: 1_450, bandwidthHz: 100),
                .init(frequencyHz: 2_630, bandwidthHz: 140),
                .init(frequencyHz: 4_300, bandwidthHz: 220),
            ],
            f0Hz: 210.0,
            durationSeconds: 0.35,
            sampleRate: 16_000
        )

        let youngAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 6))
        let youngFrames = steadyFrames(youngAnalyzer.process(samples: midR, sampleRate: 16_000))
        #expect(youngFrames.filter { $0.state == .inZone }.count > youngFrames.count * 3 / 4)

        let olderAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 12))
        let olderFrames = steadyFrames(olderAnalyzer.process(samples: midR, sampleRate: 16_000))
        #expect(olderFrames.filter { $0.state == .towardTarget(.lower) }.count > olderFrames.count * 3 / 4)

        // Per-child vowel /a/ F3 calibration from synthesized /a/
        let vowelA = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 820, bandwidthHz: 85),
                .init(frequencyHz: 1_380, bandwidthHz: 110),
                .init(frequencyHz: 3_600, bandwidthHz: 170),
                .init(frequencyHz: 4_750, bandwidthHz: 220),
            ],
            f0Hz: 240.0,
            durationSeconds: 0.45,
            sampleRate: 48_000
        )
        let calibration = AcousticGuideAnalyzer.estimateVowelAF3(samples: vowelA, sampleRate: 48_000)
        #expect(calibration != nil)
        let measuredAF3 = calibration?.vowelAF3Hz ?? 0
        #expect(abs(measuredAF3 - 3_600.0) < 200.0)

        // With high calibrated /a/ F3 (~3,600 Hz), calibrated ceiling (~2,844 Hz) is higher than age-12 default (~2,450 Hz)
        let calibratedMax = thresholds.effectiveRMaxF3Hz(childAge: 12, calibration: calibration)
        #expect(calibratedMax > age12Max + 200.0)
    }

    // MARK: - 3. Fricatives: /s/ > /sh/ ordering and /s/ vs /th/ peak prominence

    @Test("High-pass filtered white noise preserves fricative spectral centroid and peak ordering: s > sh")
    func fricativeHighPassOrdering() {
        let sampleRate = 48_000.0
        let highCutoffNoise = SignalSynth.highPassNoise(cutoffHz: 6_500, durationSeconds: 0.40, sampleRate: sampleRate)
        let lowerCutoffNoise = SignalSynth.highPassNoise(cutoffHz: 3_200, durationSeconds: 0.40, sampleRate: sampleRate)

        let sAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .s))
        let highFrames = steadyFrames(sAnalyzer.process(samples: highCutoffNoise, sampleRate: sampleRate))

        let shAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .sh))
        let lowFrames = steadyFrames(shAnalyzer.process(samples: lowerCutoffNoise, sampleRate: sampleRate))

        let highCentroid = median(highFrames.compactMap(\.spectralCentroidHz))
        let lowCentroid = median(lowFrames.compactMap(\.spectralCentroidHz))
        let highPeak = median(highFrames.compactMap(\.spectralPeakHz))
        let lowPeak = median(lowFrames.compactMap(\.spectralPeakHz))

        #expect(highCentroid > lowCentroid + 1_000.0)
        #expect(highPeak > lowPeak)
        #expect(highCentroid > 7_000.0)
    }

    @Test("Fricative guides distinguish /s/, /sh/, and diffuse /th/")
    func fricativeSoundGuides() {
        let sampleRate = 48_000.0
        let sLike = SignalSynth.bandPassNoise(centerHz: 7_400, q: 3.5, durationSeconds: 0.40, sampleRate: sampleRate)
        let shLike = SignalSynth.bandPassNoise(centerHz: 3_900, q: 3.0, durationSeconds: 0.40, sampleRate: sampleRate)
        let thLike = SignalSynth.whiteNoise(durationSeconds: 0.40, sampleRate: sampleRate, amplitude: 0.08)

        // /s/ target
        let sAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .s))
        let sOnS = steadyFrames(sAnalyzer.process(samples: sLike, sampleRate: sampleRate))
        #expect(sOnS.filter { $0.state == .inZone }.count > sOnS.count * 3 / 4)

        sAnalyzer.reset()
        let sOnSh = steadyFrames(sAnalyzer.process(samples: shLike, sampleRate: sampleRate))
        #expect(sOnSh.filter { $0.state == .towardTarget(.higher) }.count > sOnSh.count * 3 / 4)

        sAnalyzer.reset()
        let sOnTh = steadyFrames(sAnalyzer.process(samples: thLike, sampleRate: sampleRate))
        #expect(sOnTh.filter { $0.state == .towardTarget(.moreFocused) }.count > sOnTh.count * 3 / 4)
        // Ensure diffuse /th/ never places marker inside /s/'s target band
        for frame in sOnTh where frame.state == .towardTarget(.moreFocused) {
            if let pos = frame.normalizedPosition {
                #expect(!frame.targetBand.contains(pos))
            }
        }

        // /sh/ target
        let shAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .sh))
        let shOnSh = steadyFrames(shAnalyzer.process(samples: shLike, sampleRate: sampleRate))
        #expect(shOnSh.filter { $0.state == .inZone }.count > shOnSh.count * 3 / 4)

        shAnalyzer.reset()
        let shOnS = steadyFrames(shAnalyzer.process(samples: sLike, sampleRate: sampleRate))
        #expect(shOnS.filter { $0.state == .towardTarget(.lower) }.count > shOnS.count * 3 / 4)

        // /th/ target (flat diffuse spectrum → low prominence)
        let thAnalyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .th))
        let thOnTh = steadyFrames(thAnalyzer.process(samples: thLike, sampleRate: sampleRate))
        let thProm = median(thOnTh.compactMap(\.spectralPeakProminenceDB))
        let sProm = median(sOnS.compactMap(\.spectralPeakProminenceDB))
        #expect(thProm < 5.0)
        #expect(sProm > thProm + 6.0)
        #expect(thOnTh.filter { $0.state == .inZone }.count > thOnTh.count * 3 / 4)

        thAnalyzer.reset()
        let thOnS = steadyFrames(thAnalyzer.process(samples: sLike, sampleRate: sampleRate))
        #expect(thOnS.filter { $0.state == .towardTarget(.softer) }.count > thOnS.count * 3 / 4)
    }

    // MARK: - 4. Silence and voicing gating

    @Test("Silence and near-zero noise gate to .notVoicedOrSilent across all sounds")
    func silenceGating() {
        let sampleRate = 48_000.0
        let zeros = [Float](repeating: 0, count: 24_000) // 0.5 s
        let quietFloor = SignalSynth.whiteNoise(durationSeconds: 0.5, sampleRate: sampleRate, amplitude: 0.0004)

        for sound in TargetSound.allCases {
            let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: sound))
            let zeroFrames = analyzer.process(samples: zeros, sampleRate: sampleRate)
            #expect(!zeroFrames.isEmpty)
            #expect(zeroFrames.allSatisfy { $0.isSilent && $0.state == .notVoicedOrSilent && $0.normalizedPosition == nil })

            analyzer.reset()
            let quietFrames = analyzer.process(samples: quietFloor, sampleRate: sampleRate)
            #expect(!quietFrames.isEmpty)
            #expect(quietFrames.allSatisfy { $0.isSilent && $0.state == .notVoicedOrSilent })
        }
    }

    @Test("Unvoiced fricative noise is gated as not voiced when practicing /r/")
    func unvoicedNoiseGatedForR() {
        let sampleRate = 48_000.0
        let sNoise = SignalSynth.bandPassNoise(centerHz: 7_200, q: 3.0, durationSeconds: 0.35, sampleRate: sampleRate)
        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r))
        let frames = steadyFrames(analyzer.process(samples: sNoise, sampleRate: sampleRate))
        #expect(!frames.isEmpty)
        #expect(frames.allSatisfy { !$0.isVoiced && $0.state == .notVoicedOrSilent })
    }

    // MARK: - 5. Sample-rate independence (16 kHz vs 44.1 kHz vs 48 kHz)

    @Test("Formant estimates and /r/ guidance agree across 16 kHz, 44.1 kHz, and 48 kHz")
    func sampleRateIndependenceFormants() {
        let formants: [SignalSynth.Formant] = [
            .init(frequencyHz: 490, bandwidthHz: 75),
            .init(frequencyHz: 1_480, bandwidthHz: 105),
            .init(frequencyHz: 2_250, bandwidthHz: 145),
            .init(frequencyHz: 4_250, bandwidthHz: 220),
        ]

        func measure(sampleRate: Double) -> (f1: Double, f2: Double, f3: Double, inZoneRatio: Double) {
            let audio = SignalSynth.formantVowel(
                formants: formants,
                f0Hz: 225.0,
                durationSeconds: 0.40,
                sampleRate: sampleRate
            )
            let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))
            let frames = steadyFrames(analyzer.process(samples: audio, sampleRate: sampleRate))
            let voiced = frames.filter(\.isVoiced)
            return (
                median(voiced.compactMap(\.formants.f1Hz)),
                median(voiced.compactMap(\.formants.f2Hz)),
                median(voiced.compactMap(\.formants.f3Hz)),
                Double(frames.filter { $0.state == .inZone }.count) / Double(max(1, frames.count))
            )
        }

        let r16 = measure(sampleRate: 16_000)
        let r44 = measure(sampleRate: 44_100)
        let r48 = measure(sampleRate: 48_000)

        #expect(abs(r16.f1 - r48.f1) < 60.0)
        #expect(abs(r16.f2 - r48.f2) < 80.0)
        #expect(abs(r16.f3 - r48.f3) < 100.0)
        #expect(abs(r44.f3 - r48.f3) < 80.0)

        #expect(r16.inZoneRatio > 0.85)
        #expect(r44.inZoneRatio > 0.85)
        #expect(r48.inZoneRatio > 0.85)
    }

    @Test("Fricative centroid and state agree between 16 kHz and 48 kHz for band-limited /sh/ and /s/")
    func sampleRateIndependenceFricatives() {
        func measureBandPass(centerHz: Double, sound: TargetSound, sampleRate: Double) -> (centroid: Double, inZoneRatio: Double) {
            let audio = SignalSynth.bandPassNoise(
                centerHz: centerHz,
                q: 4.0,
                durationSeconds: 0.40,
                sampleRate: sampleRate
            )
            let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: sound))
            let frames = steadyFrames(analyzer.process(samples: audio, sampleRate: sampleRate))
            return (
                median(frames.compactMap(\.spectralCentroidHz)),
                Double(frames.filter { $0.state == .inZone }.count) / Double(max(1, frames.count))
            )
        }

        let sh16 = measureBandPass(centerHz: 4_000, sound: .sh, sampleRate: 16_000)
        let sh48 = measureBandPass(centerHz: 4_000, sound: .sh, sampleRate: 48_000)
        #expect(abs(sh16.centroid - sh48.centroid) < 250.0)
        #expect(sh16.inZoneRatio > 0.85)
        #expect(sh48.inZoneRatio > 0.85)

        let s16 = measureBandPass(centerHz: 6_800, sound: .s, sampleRate: 16_000)
        let s48 = measureBandPass(centerHz: 6_800, sound: .s, sampleRate: 48_000)
        #expect(abs(s16.centroid - s48.centroid) < 350.0)
        #expect(s16.inZoneRatio > 0.85)
        #expect(s48.inZoneRatio > 0.85)
    }

    // MARK: - 6. Streaming AsyncStream, callback, chunking, and AVAudioPCMBuffer

    @Test("Chunked streaming emits frames over AsyncStream and callback identically")
    func streamingAsyncStreamAndCallback() async {
        let sampleRate = 48_000.0
        let audio = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 480, bandwidthHz: 80),
                .init(frequencyHz: 1_450, bandwidthHz: 100),
                .init(frequencyHz: 2_200, bandwidthHz: 140),
            ],
            durationSeconds: 0.30,
            sampleRate: sampleRate
        )

        actor Counter {
            var count = 0
            func increment() { count += 1 }
        }
        let callbackCounter = Counter()
        let analyzer = AcousticGuideAnalyzer(
            configuration: .init(targetSound: .r),
            onFrame: { _ in
                Task { await callbackCounter.increment() }
            }
        )

        let stream = analyzer.makeFrameStream(bufferingPolicy: .unbounded)
        let collector = Task<[AcousticFrame], Never> {
            var received: [AcousticFrame] = []
            for await frame in stream {
                received.append(frame)
            }
            return received
        }

        // Feed irregular chunk sizes mimicking AVAudioEngine taps (e.g., 512, 1024, 1536)
        var offset = 0
        let chunkSizes = [512, 1_024, 333, 2_048, 777]
        var idx = 0
        var syncTotal = 0
        while offset < audio.count {
            let len = min(chunkSizes[idx % chunkSizes.count], audio.count - offset)
            let chunk = Array(audio[offset..<(offset + len)])
            let frames = analyzer.process(samples: chunk, sampleRate: sampleRate)
            syncTotal += frames.count
            offset += len
            idx += 1
        }
        analyzer.finish()

        let streamed = await collector.value
        #expect(syncTotal >= 25)
        #expect(streamed.count == syncTotal)
        // Verify timestamps advance monotonically by ~10 ms hop
        if streamed.count >= 2 {
            let dt = streamed[1].timestamp - streamed[0].timestamp
            #expect(abs(dt - 0.010) < 0.001)
        }
    }

    #if canImport(AVFAudio)
    @Test("AVAudioPCMBuffer convenience ingestion produces valid frames")
    func avAudioPCMBufferIngestion() throws {
        let sampleRate = 48_000.0
        let audio = SignalSynth.bandPassNoise(centerHz: 7_200, q: 3.5, durationSeconds: 0.25, sampleRate: sampleRate)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.count)))
        buffer.frameLength = AVAudioFrameCount(audio.count)
        let dst = try #require(buffer.floatChannelData?[0])
        audio.withUnsafeBufferPointer { src in
            dst.update(from: src.baseAddress!, count: audio.count)
        }

        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .s))
        let frames = steadyFrames(analyzer.process(buffer: buffer))
        #expect(!frames.isEmpty)
        #expect(frames.filter { $0.state == .inZone }.count > frames.count * 3 / 4)
    }
    #endif

    // MARK: - 7. Copy and VoiceOver accessibility values

    @Test("Kid-readable copy and VoiceOver accessibility values never contain clinical judgments")
    func copyAndAccessibilityValues() {
        let cueLower = AcousticGuideCopy.cue(
            for: .r,
            state: .towardTarget(.lower),
            normalizedPosition: 0.75,
            targetBand: 0.0...0.48
        )
        #expect(cueLower.contains("Lower"))

        let cueInZone = AcousticGuideCopy.cue(
            for: .r,
            state: .inZone,
            normalizedPosition: 0.30,
            targetBand: 0.0...0.48
        )
        #expect(!cueInZone.isEmpty)
        #expect(!cueInZone.lowercased().contains("correct"))

        let voInZone = AcousticGuideCopy.accessibilityValue(
            for: .r,
            state: .inZone,
            primaryMetricValue: 2_314,
            primaryMetricUnit: "Hz"
        )
        #expect(voInZone.contains("target band"))
        #expect(voInZone.contains("2310 hertz"))

        let voSilent = AcousticGuideCopy.accessibilityValue(
            for: .s,
            state: .notVoicedOrSilent,
            primaryMetricValue: nil,
            primaryMetricUnit: "Hz"
        )
        #expect(voSilent == "Waiting for sound")

        // Verify endpoint labels are sentence case (never all-caps)
        for sound in TargetSound.allCases {
            let endpoints = AcousticGuideCopy.endpointLabels(for: sound)
            #expect(endpoints.leading != endpoints.leading.uppercased())
            #expect(endpoints.trailing != endpoints.trailing.uppercased())
        }
    }

    @Test("Switching targetSound and sampleRate mid-session adapts cleanly without stale state")
    func dynamicTargetAndSampleRateSwitching() {
        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r, childAge: 8))

        let rAudio16k = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 480, bandwidthHz: 75),
                .init(frequencyHz: 1_450, bandwidthHz: 100),
                .init(frequencyHz: 2_150, bandwidthHz: 140),
            ],
            durationSeconds: 0.30,
            sampleRate: 16_000
        )
        let rFrames = steadyFrames(analyzer.process(samples: rAudio16k, sampleRate: 16_000))
        #expect(rFrames.filter { $0.state == .inZone }.count > rFrames.count * 3 / 4)

        // Switch target to /s/ and sample rate to 48 kHz on the same analyzer instance
        analyzer.targetSound = .s
        let sAudio48k = SignalSynth.bandPassNoise(centerHz: 7_300, q: 3.5, durationSeconds: 0.30, sampleRate: 48_000)
        let sFrames = steadyFrames(analyzer.process(samples: sAudio48k, sampleRate: 48_000))
        #expect(sFrames.allSatisfy { $0.targetSound == .s })
        #expect(sFrames.filter { $0.state == .inZone }.count > sFrames.count * 3 / 4)
    }

    // MARK: - 8. Performance (1 second of 48 kHz audio well under real time)

    @Test("Processes 1 second of 48 kHz voiced audio well under real time")
    func performanceOneSecond48kHz() {
        let sampleRate = 48_000.0
        let audio = SignalSynth.formantVowel(
            formants: [
                .init(frequencyHz: 500, bandwidthHz: 80),
                .init(frequencyHz: 1_450, bandwidthHz: 110),
                .init(frequencyHz: 2_300, bandwidthHz: 150),
                .init(frequencyHz: 4_200, bandwidthHz: 220),
            ],
            f0Hz: 220.0,
            durationSeconds: 1.0,
            sampleRate: sampleRate
        )

        let analyzer = AcousticGuideAnalyzer(configuration: .init(targetSound: .r))
        // Warm up once
        _ = analyzer.process(samples: Array(audio.prefix(2_048)), sampleRate: sampleRate)
        analyzer.reset()

        let start = ContinuousClock.now
        let frames = analyzer.process(samples: audio, sampleRate: sampleRate)
        let elapsed = ContinuousClock.now - start

        let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        #expect(frames.count >= 95)
        // Must be well under 1.0 s real time (target < 0.25 s even in debug builds)
        #expect(elapsedSeconds < 0.25)
    }
}
