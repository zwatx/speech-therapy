import Foundation

/// Progress for one sound, derived only from stored attempts the service answered.
/// The positive-only service says "clear" only when it is sure, so progress counts clear
/// tries out of every heard try: an unsure try isn't called wrong, it just isn't clear yet.
/// Tries without feedback are counted separately and never treated as either.
nonisolated struct SoundProgress: Equatable, Sendable {
  struct Session: Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let clear: Int
    /// Tries the service answered (clear, unsure, or an error verdict).
    let heard: Int
    let unsure: Int
    let withoutFeedback: Int
  }

  let soundID: String
  /// Attempts the service answered: clear, unsure, or an error verdict.
  let heard: Int
  let clear: Int
  let unsure: Int
  let withoutFeedback: Int
  /// Most recent first, at most `recentLimit`.
  let recent: [Verdict]
  /// Practice sessions, most recent first.
  let sessions: [Session]
  let lastPracticed: Date?

  static let recentLimit = 10

  /// Share of heard tries that were clear, or nil before any heard try.
  var clearRate: Double? { heard == 0 ? nil : Double(clear) / Double(heard) }

  var totalTries: Int { heard + withoutFeedback }

  init(soundID: String, attempts: [Attempt]) {
    self.soundID = soundID
    let mine = attempts.filter { $0.soundID == soundID }.sorted { $0.date > $1.date }
    let verdicts = mine.compactMap(\.verdict)
    heard = verdicts.count
    clear = verdicts.filter { $0 == .correct }.count
    unsure = verdicts.filter { $0 == .unsure }.count
    withoutFeedback = mine.filter { $0.verdict == nil }.count
    recent = Array(verdicts.prefix(Self.recentLimit))
    lastPracticed = mine.first?.date

    var order: [UUID] = []
    var grouped: [UUID: [Attempt]] = [:]
    for attempt in mine where attempt.kind == .practice {
      if grouped[attempt.sessionID] == nil { order.append(attempt.sessionID) }
      grouped[attempt.sessionID, default: []].append(attempt)
    }
    sessions = order.map { id in
      let tries = grouped[id] ?? []
      let v = tries.compactMap(\.verdict)
      return Session(
        id: id, date: tries.map(\.date).min() ?? .distantPast,
        clear: v.filter { $0 == .correct }.count, heard: v.count,
        unsure: v.filter { $0 == .unsure }.count,
        withoutFeedback: tries.filter { $0.verdict == nil }.count)
    }
  }

  /// Clear and heard tries within `recent`, so a list's marks and its number describe
  /// exactly the same tries.
  var recentClear: Int { recent.filter { $0 == .correct }.count }
  var recentHeard: Int { recent.count }

  /// Share of the `recent` heard tries that were clear, or nil before any heard try. Rings
  /// beside `summary` use this, so the ring and its words describe the same tries.
  var recentClearRate: Double? { recentHeard == 0 ? nil : Double(recentClear) / Double(recentHeard) }

  /// A short, child-facing line: clear tries when there are some, otherwise just the count.
  /// It never says "not clear yet"; the full breakdown is `parentSummary`.
  var summary: String {
    if recentClear > 0 { return "\(recentClear) clear" }
    if totalTries > 0 { return totalTries == 1 ? "1 try" : "\(totalTries) tries" }
    return "Not practiced yet"
  }

  /// The grown-up's line beside the `recent` marks on the Progress tab.
  var parentSummary: String {
    if recentClear > 0 { return "\(recentClear) of \(recentHeard) clear" }
    if recentHeard > 0 { return "Not clear yet" }
    if withoutFeedback > 0 {
      return withoutFeedback == 1
        ? "1 try, no feedback yet" : "\(withoutFeedback) tries, no feedback yet"
    }
    return "Not practiced yet"
  }
}
