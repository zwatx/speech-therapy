import Foundation

/// Speech sounds supported by the live "Your sound" acoustic practice guide.
public enum TargetSound: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    /// American English /ɹ/ — guided by lowered third formant (F3).
    case r
    /// Voiceless alveolar sibilant /s/ — guided by high, focused fricative energy (~6–9 kHz).
    case s
    /// Voiceless postalveolar sibilant /ʃ/ — guided by lower, focused fricative energy (~3–5 kHz).
    case sh
    /// Voiceless dental fricative /θ/ — guided by a flat, diffuse spectrum (low peak prominence).
    case th

    public var id: String { rawValue }

    /// Child-friendly display label for the sound.
    public var displayName: String {
        switch self {
        case .r: "r"
        case .s: "s"
        case .sh: "sh"
        case .th: "th"
        }
    }

    /// Spoken name used by VoiceOver.
    public var accessibilityName: String {
        switch self {
        case .r: "r"
        case .s: "s"
        case .sh: "s h"
        case .th: "t h"
        }
    }

    /// Whether this sound guide tracks voiced formants rather than fricative noise.
    public var usesFormants: Bool {
        self == .r
    }
}

/// Direction to move a measured acoustic feature toward the target band.
public enum GuideDirection: String, Codable, Sendable, Hashable {
    /// Move frequency or spectral feature lower toward the target band.
    case lower
    /// Move frequency or spectral feature higher toward the target band.
    case higher
    /// Focus the airflow into a sharper spectral peak (e.g., diffuse /th/-like sound when practicing /s/ or /sh/).
    case moreFocused
    /// Soften/diffuse the airflow into a flatter spectrum (e.g., sharp /s/-like hiss when practicing /th/).
    case softer
}

/// Qualitative real-time feedback state for the acoustic guide.
///
/// This is a live acoustic practice guide, never a correctness judgment or clinical diagnosis.
public enum GuideState: Equatable, Codable, Sendable, Hashable {
    /// Measured acoustic cue is currently inside the configured target band.
    case inZone
    /// Measured acoustic cue is active and outside the target band, with a direction to try.
    case towardTarget(GuideDirection)
    /// Audio is silent, too quiet, or not voiced (when a voiced sound like /r/ is selected).
    case notVoicedOrSilent
}

/// Estimated vocal-tract formant frequencies (in Hz) and optional bandwidths for a single frame.
public struct FormantEstimate: Equatable, Codable, Sendable, Hashable {
    public let f1Hz: Double?
    public let f2Hz: Double?
    public let f3Hz: Double?

    public let b1Hz: Double?
    public let b2Hz: Double?
    public let b3Hz: Double?

    public init(
        f1Hz: Double? = nil,
        f2Hz: Double? = nil,
        f3Hz: Double? = nil,
        b1Hz: Double? = nil,
        b2Hz: Double? = nil,
        b3Hz: Double? = nil
    ) {
        self.f1Hz = f1Hz
        self.f2Hz = f2Hz
        self.f3Hz = f3Hz
        self.b1Hz = b1Hz
        self.b2Hz = b2Hz
        self.b3Hz = b3Hz
    }
}

/// One analyzed audio frame emitted by `AcousticGuideAnalyzer`.
public struct AcousticFrame: Equatable, Codable, Sendable, Hashable {
    /// Center timestamp of this analysis frame in seconds since analyzer start or last reset.
    public let timestamp: Double
    /// Active target sound used to evaluate `state`, `normalizedPosition`, and `targetBand`.
    public let targetSound: TargetSound
    /// Qualitative guidance state for the active target sound.
    public let state: GuideState
    /// Normalized marker position in `0...1` for display on `AcousticGuideMeter`.
    /// When `state == .notVoicedOrSilent`, this reflects the resting/last clamped position (`nil` if none).
    public let normalizedPosition: Double?
    /// Target band in the same `0...1` normalized coordinate space as `normalizedPosition`.
    public let targetBand: ClosedRange<Double>

    // MARK: - Signal gating

    /// Frame root-mean-square amplitude (linear `0...1` for standard Float32 audio).
    public let rms: Float
    /// Frame level in dBFS.
    public let decibelsFS: Float
    /// True when the frame RMS is below the active silence threshold.
    public let isSilent: Bool
    /// True when the frame passes the voicing gate (periodic / tonal vocal-tract signal).
    public let isVoiced: Bool
    /// Normalized autocorrelation voicing strength (`0...1`).
    public let voicingStrength: Double

    // MARK: - Smoothed acoustic measurements

    /// Median + EMA smoothed formant estimates (Hz) for voiced frames.
    public let formants: FormantEstimate
    /// Raw (unsmoothed) per-frame formant estimates (Hz).
    public let rawFormants: FormantEstimate

    /// Smoothed spectral centroid in the 2–10 kHz band (capped by Nyquist), in Hz.
    public let spectralCentroidHz: Double?
    /// Raw (unsmoothed) spectral centroid in the 2–10 kHz band, in Hz.
    public let rawSpectralCentroidHz: Double?

    /// Smoothed spectral peak frequency in the 2–10 kHz band (from a lightly smoothed spectrum), in Hz.
    public let spectralPeakHz: Double?
    /// Raw (unsmoothed) spectral peak frequency in the 2–10 kHz band, in Hz.
    public let rawSpectralPeakHz: Double?

    /// Smoothed spectral peak prominence (dB above spectral floor in the 1.5–10 kHz band).
    /// Low values (~1–5 dB) indicate a flat, diffuse spectrum like /θ/; higher values (> 6–8 dB) indicate a focused sibilant like /s/ or /ʃ/.
    public let spectralPeakProminenceDB: Double?
    /// Raw (unsmoothed) spectral peak prominence in dB.
    public let rawSpectralPeakProminenceDB: Double?

    /// Primary measured value in physical units for optional display or VoiceOver
    /// (F3 Hz for `.r`, spectral centroid Hz for `.s`/`.sh`, peak prominence dB for `.th`).
    public let primaryMetricValue: Double?
    /// Unit string for `primaryMetricValue` (`"Hz"` or `"dB"`).
    public let primaryMetricUnit: String

    public init(
        timestamp: Double,
        targetSound: TargetSound,
        state: GuideState,
        normalizedPosition: Double?,
        targetBand: ClosedRange<Double>,
        rms: Float,
        decibelsFS: Float,
        isSilent: Bool,
        isVoiced: Bool,
        voicingStrength: Double,
        formants: FormantEstimate,
        rawFormants: FormantEstimate,
        spectralCentroidHz: Double?,
        rawSpectralCentroidHz: Double?,
        spectralPeakHz: Double?,
        rawSpectralPeakHz: Double?,
        spectralPeakProminenceDB: Double?,
        rawSpectralPeakProminenceDB: Double?,
        primaryMetricValue: Double?,
        primaryMetricUnit: String
    ) {
        self.timestamp = timestamp
        self.targetSound = targetSound
        self.state = state
        self.normalizedPosition = normalizedPosition
        self.targetBand = targetBand
        self.rms = rms
        self.decibelsFS = decibelsFS
        self.isSilent = isSilent
        self.isVoiced = isVoiced
        self.voicingStrength = voicingStrength
        self.formants = formants
        self.rawFormants = rawFormants
        self.spectralCentroidHz = spectralCentroidHz
        self.rawSpectralCentroidHz = rawSpectralCentroidHz
        self.spectralPeakHz = spectralPeakHz
        self.rawSpectralPeakHz = rawSpectralPeakHz
        self.spectralPeakProminenceDB = spectralPeakProminenceDB
        self.rawSpectralPeakProminenceDB = rawSpectralPeakProminenceDB
        self.primaryMetricValue = primaryMetricValue
        self.primaryMetricUnit = primaryMetricUnit
    }
}
