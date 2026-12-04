import Foundation

/// What the lips-and-jaw layer can honestly say about one try. No scores.
nonisolated enum LipResult: Equatable, Sendable {
  case inZone(look: String)
  /// A direction to move, e.g. "Round your lips and push them forward."
  case moveToward(String)
  /// Tracking was lost, too few frames, or no timing for the sound.
  case couldNotSee
}

nonisolated enum LipCheck {
  /// Frames needed inside the window before saying anything (about 30 ms at 60 Hz).
  static let minimumFrames = 2

  /// Compares the frames inside the target phone's [start, end] with the sound's target.
  /// Returns nil when the sound has no visible target.
  static func evaluate(
    soundID: String, track: MouthTrack, start: Double?, end: Double?,
    calibration: MouthCalibration
  ) -> LipResult? {
    guard let target = MouthTargets.target(for: soundID) else { return nil }
    guard let start, let end, end >= start else { return .couldNotSee }
    let window = track.frames(from: start, to: end)
    guard window.count >= minimumFrames else { return .couldNotSee }
    for rule in target.rules {
      let values = window.map { calibration.normalized(rule.feature, $0) }
      let value: Double
      switch rule.statistic {
      case .peak:
        // For "stay below" rules the peak is the max; for "reach" rules, too.
        value = values.max() ?? 0
      case .typical:
        value = median(values)
      }
      if value < rule.band.lowerBound, let hint = rule.below { return .moveToward(hint) }
      if value > rule.band.upperBound, let hint = rule.above { return .moveToward(hint) }
    }
    return .inZone(look: target.look)
  }

  static func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
  }
}
