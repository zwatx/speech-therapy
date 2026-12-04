import Foundation

// Layer 1, "Your lips and jaw". ARKit blend-shape coefficients are relative 0–1 expression
// values, not millimetres, and have not been validated for children. Everything here is
// normalized to the child's own range and reported as plain qualitative states.

/// The raw ARKit blend shapes Cadence reads (names match ARFaceAnchor.BlendShapeLocation).
nonisolated enum BlendShape: String, CaseIterable, Codable, Sendable {
  case jawOpen, mouthClose, mouthFunnel, mouthPucker
  case mouthStretchLeft, mouthStretchRight, mouthSmileLeft, mouthSmileRight
  case mouthRollLower, mouthRollUpper, mouthShrugLower, mouthShrugUpper
  case mouthPressLeft, mouthPressRight, mouthUpperUpLeft, mouthUpperUpRight
  case mouthLowerDownLeft, mouthLowerDownRight, tongueOut
}

/// One face-tracking sample. Lives only in memory for the current attempt.
nonisolated struct MouthFrame: Equatable, Sendable {
  /// Host-clock seconds (ARFrame.timestamp).
  let timestamp: TimeInterval
  let tracked: Bool
  let shapes: [BlendShape: Float]

  func value(_ shape: BlendShape) -> Double {
    guard let v = shapes[shape], v.isFinite else { return 0 }
    return min(max(Double(v), 0), 1)
  }
}

/// Visible mouth features derived from blend shapes.
nonisolated enum MouthFeature: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
  case jawOpen, lipClosure, rounding, spread, lowerLipTuck, tongueOut

  func raw(_ frame: MouthFrame) -> Double {
    switch self {
    case .jawOpen: frame.value(.jawOpen)
    case .lipClosure:
      max(
        frame.value(.mouthClose),
        (frame.value(.mouthPressLeft) + frame.value(.mouthPressRight)) / 2)
    case .rounding: max(frame.value(.mouthFunnel), frame.value(.mouthPucker))
    case .spread:
      max(
        (frame.value(.mouthStretchLeft) + frame.value(.mouthStretchRight)) / 2,
        (frame.value(.mouthSmileLeft) + frame.value(.mouthSmileRight)) / 2)
    case .lowerLipTuck: frame.value(.mouthRollLower)
    case .tongueOut: frame.value(.tongueOut)
    }
  }

  /// Plain words for the live indicator.
  var label: String {
    switch self {
    case .jawOpen: "Open"
    case .lipClosure: "Lips together"
    case .rounding: "Round"
    case .spread: "Smile"
    case .lowerLipTuck: "Lip tucked"
    case .tongueOut: "Tongue out"
    }
  }
}

/// The child's own range per feature, from an optional 15-second calibration. Only these
/// scalars are kept; no images or frame series.
nonisolated struct MouthCalibration: Codable, Equatable, Sendable {
  struct Range: Codable, Equatable, Sendable {
    var rest: Double
    var max: Double
  }

  var ranges: [MouthFeature: Range]
  var date: Date

  /// Typical adult ranges, used until the child calibrates. Deliberately generous.
  static let uncalibrated = MouthCalibration(
    ranges: [
      .jawOpen: Range(rest: 0.02, max: 0.55),
      .lipClosure: Range(rest: 0.02, max: 0.45),
      .rounding: Range(rest: 0.05, max: 0.6),
      .spread: Range(rest: 0.05, max: 0.55),
      .lowerLipTuck: Range(rest: 0.03, max: 0.5),
      .tongueOut: Range(rest: 0.0, max: 0.5),
    ], date: .distantPast)

  /// 0 at rest, 1 at the child's largest calibrated movement.
  func normalized(_ feature: MouthFeature, _ frame: MouthFrame) -> Double {
    let raw = feature.raw(frame)
    let range = ranges[feature] ?? Self.uncalibrated.ranges[feature]!
    let span = range.max - range.rest
    guard span > 0.02 else { return 0 }
    return min(max((raw - range.rest) / span, 0), 1)
  }
}

/// A short window of frames, aligned to the recording's clock.
nonisolated struct MouthTrack: Sendable {
  let frames: [MouthFrame]
  /// Host-clock time of the recording's first audio sample.
  let audioStart: TimeInterval?

  /// A sanity check on the two clocks: the face frames must cover the recording, give or
  /// take a quarter second. If they don't, nothing is compared (fail closed).
  func overlaps(recordingDuration: Double, tolerance: Double = 0.25) -> Bool {
    guard let audioStart, let first = frames.first?.timestamp, let last = frames.last?.timestamp
    else { return false }
    return first - audioStart <= tolerance
      && last - audioStart >= recordingDuration - tolerance
      && last - audioStart <= recordingDuration + 2
  }

  /// Tracked frames whose time (relative to the audio start) falls in [start, end] ± pad.
  func frames(from start: Double, to end: Double, padding: Double = 0.04) -> [MouthFrame] {
    guard let audioStart else { return [] }
    return frames.filter {
      let t = $0.timestamp - audioStart
      return $0.tracked && t >= start - padding && t <= end + padding
    }
  }
}
