import Foundation

/// What one recorded try means for the child, derived only from the service's answer.
/// Nothing here guesses: when the service is unsure or unavailable, the outcome says so.
nonisolated enum TryOutcome: Equatable, Sendable {
  /// The target sound came out as expected.
  case clear(Feedback)
  /// The service heard an error on the target sound. The positive-only service
  /// (cadence-phone-v3-positive-only) never returns one; kept for models that do.
  case tryAgain(Feedback)
  /// Not confirmed clear: the service wasn't sure. Never shown as wrong.
  case unsure(Feedback)
  /// The recording wasn't usable (silence, too quiet, clipped…). Doesn't use up a try.
  case notCaught(QualityReason)
  /// The recording didn't sound like the prompt word. Doesn't use up a try.
  case differentWord
  /// No feedback service was reachable. The try still counts as practice, without a verdict.
  case noFeedback

  /// The parts of a service answer that the result screen and the store need.
  struct Feedback: Equatable, Sendable {
    let verdict: Verdict
    let heardPhone: String?
    let pattern: String?
    let confidence: Double?
    let start: Double?
    let end: Double?
    let modelVersion: String
  }

  init(response: AnalysisResponse, word: PracticeWord) {
    guard response.quality.usable else {
      self = .notCaught(response.quality.reason ?? .noSpeech)
      return
    }
    if response.wordMatch?.matched == false {
      self = .differentWord
      return
    }
    // Use a verdict only when it is clearly about this word's target sound.
    guard response.wordMatch?.matched == true,
      let target = response.targets.first(where: {
        $0.index == word.targetIndex && $0.expected.uppercased() == word.targetPhone
      })
    else {
      self = .unsure(
        Feedback(
          verdict: .unsure, heardPhone: nil, pattern: nil, confidence: nil, start: nil, end: nil,
          modelVersion: response.modelVersion))
      return
    }
    let feedback = Feedback(
      verdict: target.verdict, heardPhone: target.heard, pattern: target.pattern,
      confidence: target.confidence, start: target.start, end: target.end,
      modelVersion: response.modelVersion)
    switch target.verdict {
    case .correct: self = .clear(feedback)
    case .substitution, .distortion, .omission: self = .tryAgain(feedback)
    case .unsure: self = .unsure(feedback)
    }
  }

  var feedback: Feedback? {
    switch self {
    case .clear(let f), .tryAgain(let f), .unsure(let f): f
    case .notCaught, .differentWord, .noFeedback: nil
    }
  }

  var isClear: Bool { if case .clear = self { true } else { false } }
  var isTryAgain: Bool { if case .tryAgain = self { true } else { false } }

  /// Whether this try uses up one of the session's tries.
  var countsAsTry: Bool {
    switch self {
    case .clear, .tryAgain, .unsure, .noFeedback: true
    case .notCaught, .differentWord: false
    }
  }
}
