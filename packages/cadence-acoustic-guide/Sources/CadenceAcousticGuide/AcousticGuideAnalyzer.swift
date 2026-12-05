import Accelerate
import Foundation
import Synchronization

#if canImport(AVFAudio)
import AVFAudio
#endif

/// Real-time acoustic analyzer powering Cadence's "Your sound" practice guide.
///
/// `AcousticGuideAnalyzer` is `Sendable` and safe to feed from an `AVAudioEngine` input tap
/// while consuming `AcousticFrame` updates from an `AsyncStream` or callback on any actor.
///
/// This analyzer provides a live acoustic practice guide measured from audio — never a
/// clinical diagnosis or pronunciation correctness judgment.
public final class AcousticGuideAnalyzer: Sendable {
    private struct Pipeline {
        let sampleRate: Double
        let frameLength: Int
        let hopLength: Int
        let resampler: AntiAliasedResampler
        var lpcTracker: LPCFormantTracker
        let fricativeAnalyzer: FricativeAnalyzer
    }

    private struct State {
        var config: AcousticGuideConfiguration
        var pipeline: Pipeline?

        // Incoming mono Float32 sample ring (compacted lazily via readOffset for amortized O(1))
        var sampleBuffer: [Float] = []
        var readOffset: Int = 0
        var totalSamplesConsumed: Int = 0

        // Smoothers
        var f1Smoother: MedianEMASmoother
        var f2Smoother: MedianEMASmoother
        var f3Smoother: MedianEMASmoother
        var centroidSmoother: MedianEMASmoother
        var peakSmoother: MedianEMASmoother
        var prominenceSmoother: MedianEMASmoother

        // Outputs
        var onFrame: (@Sendable (AcousticFrame) -> Void)?
        var continuations: [UUID: AsyncStream<AcousticFrame>.Continuation] = [:]

        init(config: AcousticGuideConfiguration, onFrame: (@Sendable (AcousticFrame) -> Void)?) {
            self.config = config
            self.onFrame = onFrame
            self.f1Smoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
            self.f2Smoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
            self.f3Smoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
            self.centroidSmoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
            self.peakSmoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
            self.prominenceSmoother = MedianEMASmoother(
                windowSize: config.medianWindowSize,
                alpha: config.emaAlpha,
                resetAfterInactiveFrames: config.smootherResetAfterInactiveFrames
            )
        }

        mutating func rebuildSmoothers() {
            let w = config.medianWindowSize
            let a = config.emaAlpha
            let r = config.smootherResetAfterInactiveFrames
            f1Smoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
            f2Smoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
            f3Smoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
            centroidSmoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
            peakSmoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
            prominenceSmoother = MedianEMASmoother(windowSize: w, alpha: a, resetAfterInactiveFrames: r)
        }

        mutating func resetBuffersAndSmoothers() {
            sampleBuffer.removeAll(keepingCapacity: true)
            readOffset = 0
            totalSamplesConsumed = 0
            f1Smoother.reset()
            f2Smoother.reset()
            f3Smoother.reset()
            centroidSmoother.reset()
            peakSmoother.reset()
            prominenceSmoother.reset()
        }

        mutating func ensurePipeline(for sampleRate: Double) -> Pipeline? {
            // Validate here so initialization, mutations and decoded configurations agree.
            guard config.frameDuration.isFinite, config.frameDuration > 0,
                  config.hopDuration > 0, config.hopDuration <= config.frameDuration,
                  config.frameDuration * sampleRate <= 65_536 else { return nil }
            if let existing = pipeline, abs(existing.sampleRate - sampleRate) < 0.5 {
                return existing
            }
            // Sample rate changed or first call: rebuild rate-dependent DSP stages cleanly.
            resetBuffersAndSmoothers()
            let frameLen = max(64, Int((config.frameDuration * sampleRate).rounded()))
            let hopLen = max(16, Int((config.hopDuration * sampleRate).rounded()))
            let effectiveLPCRate = min(sampleRate, config.lpcTargetSampleRate)
            let resampler = AntiAliasedResampler(
                inputSampleRate: sampleRate,
                outputSampleRate: effectiveLPCRate
            )
            let tracker = LPCFormantTracker(
                sampleRate: effectiveLPCRate,
                orderOverride: config.lpcOrderOverride,
                preEmphasis: config.preEmphasisCoefficient
            )
            let fricative = FricativeAnalyzer(sampleRate: sampleRate, frameLength: frameLen)
            let created = Pipeline(
                sampleRate: sampleRate,
                frameLength: frameLen,
                hopLength: hopLen,
                resampler: resampler,
                lpcTracker: tracker,
                fricativeAnalyzer: fricative
            )
            pipeline = created
            return created
        }
    }

    private let mutex: Mutex<State>

    /// Creates a new streaming acoustic guide analyzer.
    /// - Parameters:
    ///   - configuration: Acoustic guide thresholds, framing, age, and optional calibration.
    ///   - onFrame: Optional callback invoked synchronously for every emitted `AcousticFrame`.
    public init(
        configuration: AcousticGuideConfiguration = AcousticGuideConfiguration(),
        onFrame: (@Sendable (AcousticFrame) -> Void)? = nil
    ) {
        self.mutex = Mutex(State(config: configuration, onFrame: onFrame))
    }

    deinit {
        finish()
    }

    // MARK: - Configuration accessors

    public var configuration: AcousticGuideConfiguration {
        get { mutex.withLock { $0.config } }
        set {
            mutex.withLock { state in
                let smoothingChanged =
                    state.config.medianWindowSize != newValue.medianWindowSize
                    || state.config.emaAlpha != newValue.emaAlpha
                    || state.config.smootherResetAfterInactiveFrames != newValue.smootherResetAfterInactiveFrames
                let pipelineChanged =
                    state.config.frameDuration != newValue.frameDuration
                    || state.config.hopDuration != newValue.hopDuration
                    || state.config.lpcTargetSampleRate != newValue.lpcTargetSampleRate
                    || state.config.lpcOrderOverride != newValue.lpcOrderOverride
                    || state.config.preEmphasisCoefficient != newValue.preEmphasisCoefficient
                state.config = newValue
                if smoothingChanged {
                    state.rebuildSmoothers()
                }
                if pipelineChanged {
                    state.pipeline = nil
                }
            }
        }
    }

    public var targetSound: TargetSound {
        get { mutex.withLock { $0.config.targetSound } }
        set { mutex.withLock { $0.config.targetSound = newValue } }
    }

    public var childAge: Double {
        get { mutex.withLock { $0.config.childAge } }
        set { mutex.withLock { $0.config.childAge = newValue } }
    }

    public var calibration: AcousticCalibration? {
        get { mutex.withLock { $0.config.calibration } }
        set { mutex.withLock { $0.config.calibration = newValue } }
    }

    public var thresholds: AcousticThresholds {
        get { mutex.withLock { $0.config.thresholds } }
        set { mutex.withLock { $0.config.thresholds = newValue } }
    }

    public func setOnFrame(_ handler: (@Sendable (AcousticFrame) -> Void)?) {
        mutex.withLock { $0.onFrame = handler }
    }

    // MARK: - AsyncStream subscription

    /// Convenience stream of live `AcousticFrame` updates (keeps the newest 64 frames if the UI falls behind).
    public var frames: AsyncStream<AcousticFrame> {
        makeFrameStream()
    }

    /// Creates a new independent `AsyncStream` subscriber receiving every emitted `AcousticFrame`.
    public func makeFrameStream(
        bufferingPolicy: AsyncStream<AcousticFrame>.Continuation.BufferingPolicy = .bufferingNewest(64)
    ) -> AsyncStream<AcousticFrame> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: bufferingPolicy) { continuation in
            mutex.withLock { state in
                state.continuations[id] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                _ = self?.mutex.withLock { state in
                    state.continuations.removeValue(forKey: id)
                }
            }
        }
    }

    // MARK: - Audio ingestion

    /// Feeds a chunk of mono Float32 PCM samples at `sampleRate` Hz and returns any newly produced frames.
    @discardableResult
    public func process(samples: [Float], sampleRate: Double) -> [AcousticFrame] {
        samples.withUnsafeBufferPointer { buffer in
            process(samples: buffer, sampleRate: sampleRate)
        }
    }

    /// Feeds a buffer pointer of mono Float32 PCM samples at `sampleRate` Hz and returns any newly produced frames.
    @discardableResult
    public func process(samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> [AcousticFrame] {
        guard !samples.isEmpty, sampleRate.isFinite, sampleRate >= 4_000 else {
            return []
        }

        let (emitted, callback, continuations): (
            [AcousticFrame],
            (@Sendable (AcousticFrame) -> Void)?,
            [AsyncStream<AcousticFrame>.Continuation]
        ) = mutex.withLock { state in
            guard var pipeline = state.ensurePipeline(for: sampleRate) else {
                return ([], state.onFrame, Array(state.continuations.values))
            }
            state.sampleBuffer.append(contentsOf: samples)

            var produced: [AcousticFrame] = []
            let frameLen = pipeline.frameLength
            let hopLen = pipeline.hopLength

            while state.sampleBuffer.count - state.readOffset >= frameLen {
                let startOffset = state.readOffset
                let frameCenterSample = state.totalSamplesConsumed + frameLen / 2
                let timestamp = Double(frameCenterSample) / sampleRate

                let frame = state.sampleBuffer.withUnsafeBufferPointer { buf -> AcousticFrame? in
                    let frameSlice = UnsafeBufferPointer(
                        start: buf.baseAddress?.advanced(by: startOffset),
                        count: frameLen
                    )
                    return Self.analyzeSingleFrame(
                        frameSlice,
                        timestamp: timestamp,
                        pipeline: &pipeline,
                        state: &state
                    )
                }

                if let frame { produced.append(frame) }
                state.readOffset += hopLen
                state.totalSamplesConsumed += hopLen
            }

            // Persist mutated pipeline (e.g., cached Hamming window)
            state.pipeline = pipeline

            // Compact prefix lazily to keep memory bounded without O(n) per hop
            if state.readOffset >= 4_096 && state.readOffset * 2 >= state.sampleBuffer.count {
                state.sampleBuffer.removeFirst(min(state.readOffset, state.sampleBuffer.count))
                state.readOffset = 0
            }

            return (produced, state.onFrame, Array(state.continuations.values))
        }

        // Deliver callbacks and stream yields outside the lock to prevent re-entrancy deadlocks.
        if !emitted.isEmpty {
            for frame in emitted {
                callback?(frame)
                for continuation in continuations {
                    continuation.yield(frame)
                }
            }
        }
        return emitted
    }

    #if canImport(AVFAudio)
    /// Convenience method for feeding buffers directly from `AVAudioEngine.inputNode.installTap`.
    ///
    /// Expects non-interleaved Float32 PCM buffers (the default format for `AVAudioEngine` taps).
    /// If the buffer has multiple channels, channel 0 is analyzed.
    @discardableResult
    public func process(buffer: AVAudioPCMBuffer) -> [AcousticFrame] {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else {
            return []
        }
        let sampleRate = buffer.format.sampleRate
        let monoPointer = UnsafeBufferPointer(start: channelData[0], count: frameCount)
        return process(samples: monoPointer, sampleRate: sampleRate)
    }
    #endif

    /// Clears buffered samples, smoothing history, and timestamp counter for a new recording.
    public func reset() {
        mutex.withLock { state in
            state.resetBuffersAndSmoothers()
        }
    }

    /// Completes all active `AsyncStream` subscribers.
    public func finish() {
        let continuations: [AsyncStream<AcousticFrame>.Continuation] = mutex.withLock { state in
            let list = Array(state.continuations.values)
            state.continuations.removeAll()
            return list
        }
        for continuation in continuations {
            continuation.finish()
        }
    }

    // MARK: - Per-child vowel /ɑ/ calibration

    /// Estimates a child's baseline vowel `/ɑ/` ("ah") third formant (F3) from a short mono recording.
    ///
    /// Returns `nil` if fewer than 5 voiced frames with physiologically plausible `/ɑ/` F3 values
    /// (`2,200–4,500 Hz`) are found.
    public static func estimateVowelAF3(
        samples: [Float],
        sampleRate: Double,
        configuration: AcousticGuideConfiguration = AcousticGuideConfiguration()
    ) -> AcousticCalibration? {
        var cfg = configuration
        cfg.targetSound = .r
        let analyzer = AcousticGuideAnalyzer(configuration: cfg)
        let frames = analyzer.process(samples: samples, sampleRate: sampleRate)

        let f3Values = frames.compactMap { frame -> Double? in
            guard frame.isVoiced, let f3 = frame.rawFormants.f3Hz else { return nil }
            guard (2_200.0...4_500.0).contains(f3) else { return nil }
            return f3
        }.sorted()

        guard f3Values.count >= 5 else { return nil }
        let mid = f3Values.count / 2
        let medianF3 = f3Values.count % 2 == 1
            ? f3Values[mid]
            : 0.5 * (f3Values[mid - 1] + f3Values[mid])
        return AcousticCalibration(vowelAF3Hz: medianF3)
    }

    // MARK: - Per-frame analysis

    private static func analyzeSingleFrame(
        _ frame: UnsafeBufferPointer<Float>,
        timestamp: Double,
        pipeline: inout Pipeline,
        state: inout State
    ) -> AcousticFrame? {
        let config = state.config
        let thresholds = config.thresholds

        // 1. RMS & dBFS via Accelerate
        var rms: Float = 0
        if let base = frame.baseAddress, !frame.isEmpty {
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(frame.count))
        }
        guard rms.isFinite, frame.allSatisfy({ $0.isFinite }) else { return nil }
        let dbFS: Float = 20.0 * log10(max(rms, 1e-7))

        let activeSilenceThreshold = config.targetSound.usesFormants
            ? config.silenceThresholdRMS
            : config.fricativeSilenceThresholdRMS
        let isSilent = rms < activeSilenceThreshold

        let targetBand = thresholds.normalizedTargetBand(
            for: config.targetSound,
            childAge: config.childAge,
            calibration: config.calibration,
            sampleRate: pipeline.sampleRate
        )

        if isSilent {
            _ = state.f1Smoother.update(with: nil)
            _ = state.f2Smoother.update(with: nil)
            _ = state.f3Smoother.update(with: nil)
            _ = state.centroidSmoother.update(with: nil)
            _ = state.peakSmoother.update(with: nil)
            _ = state.prominenceSmoother.update(with: nil)

            return AcousticFrame(
                timestamp: timestamp,
                targetSound: config.targetSound,
                state: .notVoicedOrSilent,
                normalizedPosition: nil,
                targetBand: targetBand,
                rms: rms,
                decibelsFS: dbFS,
                isSilent: true,
                isVoiced: false,
                voicingStrength: 0,
                formants: FormantEstimate(),
                rawFormants: FormantEstimate(),
                spectralCentroidHz: nil,
                rawSpectralCentroidHz: nil,
                spectralPeakHz: nil,
                rawSpectralPeakHz: nil,
                spectralPeakProminenceDB: nil,
                rawSpectralPeakProminenceDB: nil,
                primaryMetricValue: nil,
                primaryMetricUnit: config.targetSound == .th ? "dB" : "Hz"
            )
        }

        // 2. Native-rate spectral analysis (2–10 kHz fricative band + energy ratios)
        let spectral = pipeline.fricativeAnalyzer.analyze(frame: frame)

        guard spectral.centroidHz?.isFinite != false,
              spectral.peakHz?.isFinite != false,
              spectral.peakProminenceDB?.isFinite != false,
              spectral.fricativeBandEnergyRatio.isFinite,
              spectral.lowBandEnergyRatio.isFinite,
              spectral.lowToMidFlatness.isFinite else { return nil }

        // 3. Downsampled vocal-tract frame for voicing + LPC formant estimation
        let lpcFrame = pipeline.resampler.resample(frame)
        var lpcRMS: Float = 0
        if !lpcFrame.isEmpty {
            vDSP_rmsqv(lpcFrame, 1, &lpcRMS, vDSP_Length(lpcFrame.count))
        }
        guard lpcRMS.isFinite else { return nil }
        // Reject purely high-frequency fricative noise whose attenuated low-pass tail could look narrowband.
        let hasVocalTractEnergy = (lpcRMS >= config.silenceThresholdRMS)
            && (lpcRMS >= rms * 0.25)
            && (spectral.fricativeBandEnergyRatio < 0.85)
        let voicingStrength = hasVocalTractEnergy ? pipeline.lpcTracker.voicingStrength(for: lpcFrame) : 0.0
        guard voicingStrength.isFinite else { return nil }
        let isVoiced = hasVocalTractEnergy && (
            voicingStrength >= config.voicingAutocorrelationThreshold
            || (spectral.lowToMidFlatness < 0.10 && spectral.lowBandEnergyRatio > 0.30)
        )

        // 4. Formant estimation (on voiced frames)
        let rawFormants: FormantEstimate
        let smoothedFormants: FormantEstimate
        if isVoiced {
            rawFormants = pipeline.lpcTracker.estimateFormants(for: lpcFrame)
            let sf1 = state.f1Smoother.update(with: rawFormants.f1Hz, holdBriefGap: true)
            let sf2 = state.f2Smoother.update(with: rawFormants.f2Hz, holdBriefGap: true)
            let sf3 = state.f3Smoother.update(with: rawFormants.f3Hz, holdBriefGap: true)
            smoothedFormants = FormantEstimate(
                f1Hz: sf1,
                f2Hz: sf2,
                f3Hz: sf3,
                b1Hz: rawFormants.b1Hz,
                b2Hz: rawFormants.b2Hz,
                b3Hz: rawFormants.b3Hz
            )
        } else {
            rawFormants = FormantEstimate()
            _ = state.f1Smoother.update(with: nil)
            _ = state.f2Smoother.update(with: nil)
            _ = state.f3Smoother.update(with: nil)
            smoothedFormants = FormantEstimate()
        }

        // 5. Fricative feature smoothing (when active energy exists in 2–10 kHz)
        let hasFricativeEnergy = (rms >= config.fricativeSilenceThresholdRMS)
            && (spectral.fricativeBandEnergyRatio >= config.minFricativeBandEnergyRatio)

        let smoothedCentroid: Double?
        let smoothedPeak: Double?
        let smoothedProminence: Double?
        if hasFricativeEnergy {
            smoothedCentroid = state.centroidSmoother.update(with: spectral.centroidHz)
            smoothedPeak = state.peakSmoother.update(with: spectral.peakHz)
            smoothedProminence = state.prominenceSmoother.update(with: spectral.peakProminenceDB)
        } else {
            _ = state.centroidSmoother.update(with: nil)
            _ = state.peakSmoother.update(with: nil)
            _ = state.prominenceSmoother.update(with: nil)
            smoothedCentroid = nil
            smoothedPeak = nil
            smoothedProminence = nil
        }

        // 6. Sound-specific guidance evaluation
        let evaluation = evaluateGuide(
            sound: config.targetSound,
            config: config,
            sampleRate: pipeline.sampleRate,
            targetBand: targetBand,
            isVoiced: isVoiced,
            hasFricativeEnergy: hasFricativeEnergy,
            smoothedFormants: smoothedFormants,
            smoothedCentroidHz: smoothedCentroid,
            smoothedProminenceDB: smoothedProminence
        )

        return AcousticFrame(
            timestamp: timestamp,
            targetSound: config.targetSound,
            state: evaluation.state,
            normalizedPosition: evaluation.position,
            targetBand: targetBand,
            rms: rms,
            decibelsFS: dbFS,
            isSilent: false,
            isVoiced: isVoiced,
            voicingStrength: voicingStrength,
            formants: smoothedFormants,
            rawFormants: rawFormants,
            spectralCentroidHz: smoothedCentroid,
            rawSpectralCentroidHz: spectral.centroidHz,
            spectralPeakHz: smoothedPeak,
            rawSpectralPeakHz: spectral.peakHz,
            spectralPeakProminenceDB: smoothedProminence,
            rawSpectralPeakProminenceDB: spectral.peakProminenceDB,
            primaryMetricValue: evaluation.primaryValue,
            primaryMetricUnit: evaluation.primaryUnit
        )
    }

    private struct GuideEvaluation {
        let state: GuideState
        let position: Double?
        let primaryValue: Double?
        let primaryUnit: String
    }

    private static func evaluateGuide(
        sound: TargetSound,
        config: AcousticGuideConfiguration,
        sampleRate: Double,
        targetBand: ClosedRange<Double>,
        isVoiced: Bool,
        hasFricativeEnergy: Bool,
        smoothedFormants: FormantEstimate,
        smoothedCentroidHz: Double?,
        smoothedProminenceDB: Double?
    ) -> GuideEvaluation {
        let thresholds = config.thresholds

        switch sound {
        case .r:
            guard isVoiced, let f3 = smoothedFormants.f3Hz else {
                return GuideEvaluation(state: .notVoicedOrSilent, position: nil, primaryValue: nil, primaryUnit: "Hz")
            }
            let maxF3 = thresholds.effectiveRMaxF3Hz(childAge: config.childAge, calibration: config.calibration)
            let minF3 = thresholds.rMinF3Hz
            let pos = thresholds.normalize(f3, in: thresholds.rDisplayRangeHz)

            let guideState: GuideState
            if f3 > maxF3 {
                guideState = .towardTarget(.lower)
            } else if f3 < minF3 {
                guideState = .towardTarget(.higher)
            } else {
                guideState = .inZone
            }
            return GuideEvaluation(state: guideState, position: pos, primaryValue: f3, primaryUnit: "Hz")

        case .s:
            guard hasFricativeEnergy, let centroid = smoothedCentroidHz, let prominence = smoothedProminenceDB else {
                return GuideEvaluation(state: .notVoicedOrSilent, position: nil, primaryValue: nil, primaryUnit: "Hz")
            }
            let scale = thresholds.effectiveFricativeDisplayRange(sampleRate: sampleRate)
            let effectiveHigh = min(thresholds.sTargetBandHz.upperBound, scale.upperBound)
            let effectiveLow = min(thresholds.sTargetBandHz.lowerBound, effectiveHigh - 400.0)

            // Separate flat/diffuse /θ/-like spectra from focused sibilant /s/.
            if prominence < thresholds.minSibilantProminenceDB {
                let ratio = min(max(prominence / max(thresholds.minSibilantProminenceDB, 1e-3), 0.0), 0.92)
                let offsetPos = max(0.0, targetBand.lowerBound * ratio)
                return GuideEvaluation(
                    state: .towardTarget(.moreFocused),
                    position: offsetPos,
                    primaryValue: centroid,
                    primaryUnit: "Hz"
                )
            }

            let pos = thresholds.normalize(centroid, in: scale)
            let guideState: GuideState
            if centroid < effectiveLow {
                guideState = .towardTarget(.higher)
            } else if centroid > effectiveHigh {
                guideState = .towardTarget(.lower)
            } else {
                guideState = .inZone
            }
            return GuideEvaluation(state: guideState, position: pos, primaryValue: centroid, primaryUnit: "Hz")

        case .sh:
            guard hasFricativeEnergy, let centroid = smoothedCentroidHz, let prominence = smoothedProminenceDB else {
                return GuideEvaluation(state: .notVoicedOrSilent, position: nil, primaryValue: nil, primaryUnit: "Hz")
            }
            let scale = thresholds.effectiveFricativeDisplayRange(sampleRate: sampleRate)

            if prominence < thresholds.minSibilantProminenceDB {
                let ratio = min(max(prominence / max(thresholds.minSibilantProminenceDB, 1e-3), 0.0), 0.92)
                let offsetPos = max(0.0, targetBand.lowerBound * ratio)
                return GuideEvaluation(
                    state: .towardTarget(.moreFocused),
                    position: offsetPos,
                    primaryValue: centroid,
                    primaryUnit: "Hz"
                )
            }

            let pos = thresholds.normalize(centroid, in: scale)
            let guideState: GuideState
            if centroid > thresholds.shTargetBandHz.upperBound {
                guideState = .towardTarget(.lower)
            } else if centroid < thresholds.shTargetBandHz.lowerBound {
                guideState = .towardTarget(.higher)
            } else {
                guideState = .inZone
            }
            return GuideEvaluation(state: guideState, position: pos, primaryValue: centroid, primaryUnit: "Hz")

        case .th:
            guard hasFricativeEnergy, let prominence = smoothedProminenceDB else {
                return GuideEvaluation(state: .notVoicedOrSilent, position: nil, primaryValue: nil, primaryUnit: "dB")
            }
            let pos = thresholds.normalize(prominence, in: thresholds.thDisplayProminenceRangeDB)
            let guideState: GuideState = prominence <= thresholds.thMaxProminenceDB
                ? .inZone
                : .towardTarget(.softer)
            return GuideEvaluation(state: guideState, position: pos, primaryValue: prominence, primaryUnit: "dB")
        }
    }
}
