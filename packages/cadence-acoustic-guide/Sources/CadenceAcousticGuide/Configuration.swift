import Foundation

/// Optional per-child acoustic calibration captured from the child's own neutral/open vowel /ɑ/ ("ah").
public struct AcousticCalibration: Equatable, Codable, Sendable, Hashable {
    /// Measured median third formant (F3) in Hz of the child's open vowel /ɑ/.
    public var vowelAF3Hz: Double?

    public init(vowelAF3Hz: Double? = nil) {
        self.vowelAF3Hz = vowelAF3Hz
    }
}

/// Configurable thresholds and meter display scales for every supported `TargetSound`.
///
/// Default values reflect published child acoustic ranges (ages 6–12); see README.md for sources.
public struct AcousticThresholds: Equatable, Codable, Sendable, Hashable {
    // MARK: - /r/ (F3 lowering)

    /// Minimum plausible F3 (Hz) treated as the low end of the /r/ target band.
    public var rMinF3Hz: Double
    /// Upper F3 ceiling (Hz) for `.inZone` at age 6 (shorter vocal tract).
    public var rMaxF3HzAge6: Double
    /// Upper F3 ceiling (Hz) for `.inZone` at age 12 (longer vocal tract).
    public var rMaxF3HzAge12: Double
    /// Ratio of calibrated vowel /ɑ/ F3 used as the `/r/` upper F3 ceiling when calibration is present.
    /// For example, 0.79 × 3,400 Hz ≈ 2,686 Hz.
    public var rCalibratedF3Ratio: Double
    /// Clamping bounds applied to the calibrated `/r/` upper F3 ceiling (Hz).
    public var rCalibratedMaxF3BoundsHz: ClosedRange<Double>
    /// Full meter display range for `/r/` F3 (Hz).
    public var rDisplayRangeHz: ClosedRange<Double>

    // MARK: - /s/ (high focused fricative)

    /// Target spectral centroid/peak range for child `/s/` (Hz).
    public var sTargetBandHz: ClosedRange<Double>
    /// Minimum spectral peak prominence (dB) required to treat a fricative as focused/sibilant rather than flat/diffuse.
    public var minSibilantProminenceDB: Double

    // MARK: - /sh/ (lower focused fricative)

    /// Target spectral centroid/peak range for child `/ʃ/` (Hz).
    public var shTargetBandHz: ClosedRange<Double>

    // MARK: - /th/ (flat, diffuse fricative)

    /// Maximum spectral peak prominence (dB) treated as flat/diffuse for `/θ/`.
    public var thMaxProminenceDB: Double
    /// Full meter display range for `/θ/` prominence (dB).
    public var thDisplayProminenceRangeDB: ClosedRange<Double>

    // MARK: - Shared fricative frequency display scale

    /// Full meter display range for `/s/` and `/ʃ/` frequency (Hz).
    public var fricativeDisplayRangeHz: ClosedRange<Double>

    public init(
        rMinF3Hz: Double = 1_400,
        rMaxF3HzAge6: Double = 2_800,
        rMaxF3HzAge12: Double = 2_450,
        rCalibratedF3Ratio: Double = 0.79,
        rCalibratedMaxF3BoundsHz: ClosedRange<Double> = 1_900...3_100,
        rDisplayRangeHz: ClosedRange<Double> = 1_400...4_000,
        sTargetBandHz: ClosedRange<Double> = 6_000...9_000,
        minSibilantProminenceDB: Double = 6.0,
        shTargetBandHz: ClosedRange<Double> = 3_000...5_000,
        thMaxProminenceDB: Double = 5.5,
        thDisplayProminenceRangeDB: ClosedRange<Double> = 0.0...16.0,
        fricativeDisplayRangeHz: ClosedRange<Double> = 2_000...10_000
    ) {
        self.rMinF3Hz = rMinF3Hz
        self.rMaxF3HzAge6 = rMaxF3HzAge6
        self.rMaxF3HzAge12 = rMaxF3HzAge12
        self.rCalibratedF3Ratio = rCalibratedF3Ratio
        self.rCalibratedMaxF3BoundsHz = rCalibratedMaxF3BoundsHz
        self.rDisplayRangeHz = rDisplayRangeHz
        self.sTargetBandHz = sTargetBandHz
        self.minSibilantProminenceDB = minSibilantProminenceDB
        self.shTargetBandHz = shTargetBandHz
        self.thMaxProminenceDB = thMaxProminenceDB
        self.thDisplayProminenceRangeDB = thDisplayProminenceRangeDB
        self.fricativeDisplayRangeHz = fricativeDisplayRangeHz
    }

    public static let `default` = AcousticThresholds()

    /// Computes the effective `/r/` upper F3 ceiling (Hz) given a child's age (6–12)
    /// and optional per-child vowel `/ɑ/` F3 calibration.
    public func effectiveRMaxF3Hz(childAge: Double, calibration: AcousticCalibration?) -> Double {
        if let vowelAF3 = calibration?.vowelAF3Hz, vowelAF3 > 1_800, vowelAF3 < 5_000 {
            let scaled = vowelAF3 * rCalibratedF3Ratio
            return min(max(scaled, rCalibratedMaxF3BoundsHz.lowerBound), rCalibratedMaxF3BoundsHz.upperBound)
        }
        let clampedAge = min(max(childAge, 6.0), 12.0)
        let t = (clampedAge - 6.0) / 6.0
        return rMaxF3HzAge6 + t * (rMaxF3HzAge12 - rMaxF3HzAge6)
    }

    /// Reference developmental vowel `/ɑ/` F3 baseline (Hz) for ages 6–12 (Lee et al., 1999).
    public static func referenceVowelAF3Hz(childAge: Double) -> Double {
        let clampedAge = min(max(childAge, 6.0), 12.0)
        let t = (clampedAge - 6.0) / 6.0
        return 3_550.0 + t * (3_050.0 - 3_550.0)
    }

    /// Normalized `0...1` target band for the requested sound, age, calibration, and sample rate.
    public func normalizedTargetBand(
        for sound: TargetSound,
        childAge: Double,
        calibration: AcousticCalibration?,
        sampleRate: Double = 48_000
    ) -> ClosedRange<Double> {
        switch sound {
        case .r:
            let maxF3 = effectiveRMaxF3Hz(childAge: childAge, calibration: calibration)
            let lo = normalize(rMinF3Hz, in: rDisplayRangeHz)
            let hi = normalize(maxF3, in: rDisplayRangeHz)
            return lo...max(lo, hi)

        case .s:
            let scale = effectiveFricativeDisplayRange(sampleRate: sampleRate)
            let effectiveHigh = min(sTargetBandHz.upperBound, scale.upperBound)
            let effectiveLow = min(sTargetBandHz.lowerBound, effectiveHigh - 400)
            let lo = normalize(effectiveLow, in: scale)
            let hi = normalize(effectiveHigh, in: scale)
            return lo...max(lo, hi)

        case .sh:
            let scale = effectiveFricativeDisplayRange(sampleRate: sampleRate)
            let lo = normalize(shTargetBandHz.lowerBound, in: scale)
            let hi = normalize(shTargetBandHz.upperBound, in: scale)
            return lo...max(lo, hi)

        case .th:
            let lo = normalize(0.0, in: thDisplayProminenceRangeDB)
            let hi = normalize(thMaxProminenceDB, in: thDisplayProminenceRangeDB)
            return lo...max(lo, hi)
        }
    }

    /// Effective fricative display frequency scale, clamped to just below Nyquist when sample rate < 20.5 kHz.
    public func effectiveFricativeDisplayRange(sampleRate: Double) -> ClosedRange<Double> {
        let nyquistCap = max(fricativeDisplayRangeHz.lowerBound + 1_000, sampleRate * 0.49)
        let upper = min(fricativeDisplayRangeHz.upperBound, nyquistCap)
        return fricativeDisplayRangeHz.lowerBound...upper
    }

    @inline(__always)
    func normalize(_ value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0.5 }
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }
}

/// Configuration for `AcousticGuideAnalyzer`.
public struct AcousticGuideConfiguration: Equatable, Codable, Sendable, Hashable {
    /// Active target sound to guide.
    public var targetSound: TargetSound
    /// Child's age in years (6–12); scales default `/r/` F3 thresholds when no vowel calibration is supplied.
    public var childAge: Double
    /// Optional per-child vowel `/ɑ/` F3 calibration.
    public var calibration: AcousticCalibration?
    /// Sound-specific acoustic thresholds.
    public var thresholds: AcousticThresholds

    /// Analysis frame duration in seconds (default 28 ms, within 25–30 ms).
    public var frameDuration: Double
    /// Analysis hop duration in seconds (default 10 ms).
    public var hopDuration: Double

    /// Maximum sample rate (Hz) used for LPC formant estimation. Higher input rates are
    /// anti-aliased and downsampled to this rate so LPC focuses its poles on vocal-tract formants.
    public var lpcTargetSampleRate: Double
    /// Optional fixed LPC order override. When `nil`, order is chosen automatically from the LPC sample rate.
    public var lpcOrderOverride: Int?
    /// Pre-emphasis filter coefficient (default 0.97).
    public var preEmphasisCoefficient: Float

    /// RMS amplitude below which a voiced frame is treated as silent (default 0.005 ≈ -46 dBFS).
    public var silenceThresholdRMS: Float
    /// RMS amplitude below which a fricative frame is treated as silent (default 0.0025 ≈ -52 dBFS).
    public var fricativeSilenceThresholdRMS: Float
    /// Minimum normalized pitch-range autocorrelation peak required to classify a frame as voiced.
    public var voicingAutocorrelationThreshold: Double
    /// Minimum fraction of `0–10 kHz` energy inside `2–10 kHz` required to activate fricative guidance.
    public var minFricativeBandEnergyRatio: Double

    /// Running median window length (frames) applied before EMA smoothing (default 5 frames = 50 ms).
    public var medianWindowSize: Int
    /// EMA smoothing factor `alpha` in `(0, 1]` applied after the median filter (default 0.35).
    public var emaAlpha: Double
    /// Consecutive silent/inactive frames before smoothing history resets (default 20 frames = 200 ms).
    public var smootherResetAfterInactiveFrames: Int

    public init(
        targetSound: TargetSound = .r,
        childAge: Double = 8.0,
        calibration: AcousticCalibration? = nil,
        thresholds: AcousticThresholds = .default,
        frameDuration: Double = 0.028,
        hopDuration: Double = 0.010,
        lpcTargetSampleRate: Double = 12_000,
        lpcOrderOverride: Int? = nil,
        preEmphasisCoefficient: Float = 0.97,
        silenceThresholdRMS: Float = 0.005,
        fricativeSilenceThresholdRMS: Float = 0.0025,
        voicingAutocorrelationThreshold: Double = 0.32,
        minFricativeBandEnergyRatio: Double = 0.20,
        medianWindowSize: Int = 5,
        emaAlpha: Double = 0.35,
        smootherResetAfterInactiveFrames: Int = 20
    ) {
        self.targetSound = targetSound
        self.childAge = childAge
        self.calibration = calibration
        self.thresholds = thresholds
        self.frameDuration = frameDuration
        self.hopDuration = hopDuration
        self.lpcTargetSampleRate = lpcTargetSampleRate
        self.lpcOrderOverride = lpcOrderOverride
        self.preEmphasisCoefficient = preEmphasisCoefficient
        self.silenceThresholdRMS = silenceThresholdRMS
        self.fricativeSilenceThresholdRMS = fricativeSilenceThresholdRMS
        self.voicingAutocorrelationThreshold = voicingAutocorrelationThreshold
        self.minFricativeBandEnergyRatio = minFricativeBandEnergyRatio
        self.medianWindowSize = max(1, medianWindowSize)
        self.emaAlpha = min(max(emaAlpha, 0.01), 1.0)
        self.smootherResetAfterInactiveFrames = max(1, smootherResetAfterInactiveFrames)
    }
}
