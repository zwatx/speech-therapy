import Foundation

/// Counting rules for a practice session, free of audio and UI so they can be tested.
nonisolated struct PracticeSession: Sendable {
  struct Try: Equatable, Sendable {
    let word: PracticeWord
    let outcome: TryOutcome
  }

  struct Tally: Equatable, Sendable {
    var clear = 0
    var tryAgain = 0
    var unsure = 0
    var withoutFeedback = 0
  }

  let id: UUID
  let soundID: String
  let words: [PracticeWord]
  let goal: Int
  private(set) var wordIndex = 0
  private(set) var tries: [Try] = []

  init(id: UUID = UUID(), soundID: String, words: [PracticeWord], goal: Int = 10) {
    self.id = id
    self.soundID = soundID
    self.words = words
    self.goal = goal
  }

  var currentWord: PracticeWord? { words.indices.contains(wordIndex) ? words[wordIndex] : nil }
  var triesUsed: Int { tries.count }
  var isFinished: Bool { triesUsed >= goal || currentWord == nil }

  /// Records an outcome for the current word. Returns whether it used up a try.
  @discardableResult
  mutating func record(_ outcome: TryOutcome) -> Bool {
    guard let word = currentWord, outcome.countsAsTry, !isFinished else { return false }
    tries.append(Try(word: word, outcome: outcome))
    return true
  }

  mutating func nextWord() {
    if wordIndex < words.count { wordIndex += 1 }
  }

  var tally: Tally {
    tries.reduce(into: Tally()) { tally, attempt in
      switch attempt.outcome {
      case .clear: tally.clear += 1
      case .tryAgain: tally.tryAgain += 1
      case .unsure: tally.unsure += 1
      case .noFeedback: tally.withoutFeedback += 1
      case .notCaught, .differentWord: break
      }
    }
  }

  /// Clear tries in a row, counting back from the latest. Unsure tries don't break or extend
  /// a run; tries without feedback end it.
  var clearStreak: Int {
    var run = 0
    for attempt in tries.reversed() {
      switch attempt.outcome {
      case .clear: run += 1
      case .unsure: continue
      default: return run
      }
    }
    return run
  }
}

/// The sound check: one word per sound, no per-word verdicts shown, unusable recordings asked
/// again.
nonisolated struct SoundCheck: Sendable {
  enum Step: Equatable, Sendable {
    case next
    /// Ask for the same word again (recording unusable or a different word).
    case again
  }

  let id: UUID
  let words: [PracticeWord]
  private(set) var index = 0
  private(set) var items: [SoundCheckRecord.Item] = []
  /// Unusable recordings for the current word.
  private(set) var retries = 0
  /// Recordings of the current word that didn't match it. Children who are still working on
  /// a sound are matched less often, so the check moves on instead of asking forever.
  private(set) var wordMisses = 0
  static let wordMissLimit = 2

  init(id: UUID = UUID(), words: [PracticeWord] = SoundCheck.standardWords) {
    self.id = id
    self.words = words
  }

  static var standardWords: [PracticeWord] {
    Sounds.checkWords.compactMap { WordLibrary.word($0.word, soundID: $0.soundID) }
  }

  var currentWord: PracticeWord? { words.indices.contains(index) ? words[index] : nil }
  var isFinished: Bool { currentWord == nil }
  var progress: Double { words.isEmpty ? 1 : Double(index) / Double(words.count) }

  mutating func record(_ outcome: TryOutcome) -> Step {
    guard let word = currentWord else { return .next }
    let finding: SoundCheckRecord.Finding
    switch outcome {
    case .clear: finding = .clear
    case .tryAgain: finding = .workOn
    case .unsure: finding = .couldNotTell
    case .differentWord:
      wordMisses += 1
      guard wordMisses >= Self.wordMissLimit else {
        retries += 1
        return .again
      }
      items.append(
        .init(
          soundID: word.soundID, word: word.text, finding: .couldNotTell, heardPhone: nil,
          verdict: nil, unmatched: true))
      advance()
      return .next
    case .notCaught, .noFeedback:
      retries += 1
      return .again
    }
    let feedback = outcome.feedback
    items.append(
      .init(
        soundID: word.soundID, word: word.text, finding: finding,
        heardPhone: feedback?.heardPhone, verdict: feedback?.verdict, pattern: feedback?.pattern))
    advance()
    return .next
  }

  /// Skips the current word; the sound is listed as "couldn't tell".
  mutating func skip() {
    guard let word = currentWord else { return }
    items.append(
      .init(
        soundID: word.soundID, word: word.text, finding: .couldNotTell, heardPhone: nil,
        verdict: nil))
    advance()
  }

  private mutating func advance() {
    index += 1
    retries = 0
    wordMisses = 0
  }

  func record(date: Date = .now) -> SoundCheckRecord {
    SoundCheckRecord(id: id, date: date, items: items)
  }
}

/// Picks what to practice next from the family's sounds and their history.
nonisolated enum NextPractice {
  /// The focus sound practiced least recently (never-practiced first, in focus order).
  static func sound(focus: [String], attempts: [Attempt]) -> String? {
    var last: [String: Date] = [:]
    for attempt in attempts where attempt.kind == .practice {
      last[attempt.soundID] = max(last[attempt.soundID] ?? .distantPast, attempt.date)
    }
    return focus.min { (last[$0] ?? .distantPast) < (last[$1] ?? .distantPast) }
  }

  /// Sounds to suggest after a check, at most three: any error verdicts first, then sounds
  /// that were heard but never confirmed clear, latest-learned first (the check runs easy to
  /// hard). Skipped words aren't suggested; nothing was heard. The grown-up can change it.
  static func suggestedFocus(from check: SoundCheckRecord) -> [String] {
    Array(check.notYetClear.filter { !$0.wasSkipped }.map(\.soundID).prefix(3))
  }
}
