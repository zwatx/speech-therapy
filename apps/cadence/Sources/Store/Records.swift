import Foundation

nonisolated struct Profile: Codable, Equatable, Sendable {
  var name: String
  var age: Int

  /// The name to use in sentences, or nil when none was given.
  var displayName: String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  static let ages = 6...12
}

/// One recorded try that reached a pronunciation outcome (or practice without feedback).
/// Recordings that weren't usable or didn't match the word are not stored.
nonisolated struct Attempt: Codable, Equatable, Identifiable, Sendable {
  enum Kind: String, Codable, Sendable { case check, practice }

  let id: UUID
  let date: Date
  let kind: Kind
  let sessionID: UUID
  let word: String
  let soundID: String
  let position: WordPosition
  let targetPhone: String
  /// nil when no feedback service was available for this try.
  let verdict: Verdict?
  let heardPhone: String?
  let pattern: String?
  let confidence: Double?
  let modelVersion: String?

  init(
    id: UUID = UUID(), date: Date = .now, kind: Kind, sessionID: UUID, word: PracticeWord,
    outcome: TryOutcome
  ) {
    self.id = id
    self.date = date
    self.kind = kind
    self.sessionID = sessionID
    self.word = word.text
    soundID = word.soundID
    position = word.position
    targetPhone = word.targetPhone
    let feedback = outcome.feedback
    verdict = feedback?.verdict
    heardPhone = feedback?.heardPhone
    pattern = feedback?.pattern
    confidence = feedback?.confidence
    modelVersion = feedback?.modelVersion
  }
}

/// The result of one sound check, kept so a recheck can be compared with it.
nonisolated struct SoundCheckRecord: Codable, Equatable, Identifiable, Sendable {
  enum Finding: String, Codable, Sendable {
    /// The service heard the sound clearly.
    case clear
    /// The service heard an error; worth practicing. Only a model that returns error
    /// verdicts produces this; the positive-only service never does.
    case workOn
    /// Not confirmed clear: the service was unsure, the word couldn't be matched, or the word
    /// was skipped. Shown as "not clear yet", never as wrong.
    case couldNotTell
  }

  struct Item: Codable, Equatable, Sendable {
    let soundID: String
    let word: String
    let finding: Finding
    let heardPhone: String?
    let verdict: Verdict?
    /// The named error pattern, when the service gave one (contract v1.1).
    var pattern: String? = nil
    /// The recording never matched the prompt word, so the check moved on without a verdict.
    var unmatched: Bool? = nil

    /// Skipped by the grown-up: nothing was heard, so it isn't suggested for practice.
    var wasSkipped: Bool { finding == .couldNotTell && verdict == nil && unmatched != true }
  }

  let id: UUID
  let date: Date
  let items: [Item]

  func finding(for soundID: String) -> Finding? {
    items.first { $0.soundID == soundID }?.finding
  }

  var soundsToWorkOn: [String] { items.filter { $0.finding == .workOn }.map(\.soundID) }

  var clearItems: [Item] { items.filter { $0.finding == .clear } }

  /// Every sound the check didn't confirm as clear, in the order to offer them for practice:
  /// error verdicts first (check order), then sounds that were heard but not confirmed, from
  /// the latest-learned check sound to the earliest, then skipped words.
  var notYetClear: [Item] {
    let heardNotClear = items.filter { $0.finding == .couldNotTell && !$0.wasSkipped }
    return items.filter { $0.finding == .workOn } + heardNotClear.reversed()
      + items.filter(\.wasSkipped)
  }
}

/// Everything Cadence keeps, as one JSON document on this device.
nonisolated struct AppData: Codable, Equatable, Sendable {
  var profile: Profile?
  /// Sounds the family chose to practice, in order.
  var focusSounds: [String] = []
  var attempts: [Attempt] = []
  var checks: [SoundCheckRecord] = []
  /// The child's own lip and jaw range, if calibrated. Scalars only, never images.
  var mouthCalibration: MouthCalibration?

  var latestCheck: SoundCheckRecord? { checks.max { $0.date < $1.date } }
}
