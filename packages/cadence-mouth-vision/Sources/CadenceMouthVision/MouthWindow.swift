import Foundation

/// Summarizes per-frame readings over a time window (for example the target phone's interval
/// from the audio alignment). Fails closed: too few clear frames gives `.couldNotSee`, never a
/// "no".
nonisolated public enum MouthWindow {
  public enum Result: String, Sendable, Equatable, Codable {
    /// At least `minSeenFrames` clear frames read `.seen`.
    case seen
    /// Every clear frame read `.notSeen`.
    case notSeen = "not_seen"
    /// Mixed or uncertain frames.
    case unsure
    /// Fewer than `minClearFrames` clear frames in the window.
    case couldNotSee = "could_not_see"
  }

  public struct Rules: Sendable, Equatable {
    /// Padding added on both sides of the window, seconds.
    public var padding = 0.04
    /// Clear frames needed before saying anything.
    public var minClearFrames = 3
    /// Clear `.seen` frames needed for `.seen` (about 2 frames ≈ 33–66 ms).
    public var minSeenFrames = 2
    public init() {}
  }

  /// States whose timestamps fall in [start − padding, end + padding]. Timestamps must already
  /// be on the same clock as start/end (map ARFrame.timestamp to audio time first).
  public static func states(_ states: [MouthState], from start: Double, to end: Double, rules: Rules = Rules())
    -> [MouthState]
  {
    states.filter { $0.timestamp >= start - rules.padding && $0.timestamp <= end + rules.padding }
  }

  public static func summarize(
    _ states: [MouthState], label: ArticulatorLabel, from start: Double, to end: Double,
    rules: Rules = Rules()
  ) -> Result {
    guard start.isFinite, end.isFinite, start >= 0, end > start,
      rules.minClearFrames >= 3, rules.minSeenFrames >= 2 else { return .couldNotSee }
    let clear = states.filter {
      $0.timestamp >= start && $0.timestamp <= end && $0.isClear && $0.articulators != nil
        && $0.confidence.isFinite && $0.confidence > 0
    }
    let times = Set(clear.map(\.timestamp))
    guard times.count == clear.count, times.count >= rules.minClearFrames,
      let first = times.min(), let last = times.max(),
      last - first >= (end - start) / 2 else { return .couldNotSee }
    let readings = clear.map { $0.reading(label) }
    if readings.filter({ $0 == .seen }).count >= rules.minSeenFrames { return .seen }
    if readings.allSatisfy({ $0 == .notSeen }) { return .notSeen }
    return .unsure
  }
}
