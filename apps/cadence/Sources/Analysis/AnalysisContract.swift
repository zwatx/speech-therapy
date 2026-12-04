import Foundation

// Cadence analysis contract v1 (work/cadence-rebuild-20261204/CONTRACT.md).
// These types mirror the wire format exactly; UI meaning lives in TryOutcome.

nonisolated struct AnalysisRequest: Codable, Equatable, Sendable {
  struct Target: Codable, Equatable, Sendable {
    let index: Int
    let phone: String
  }

  let word: String
  let pronunciation: [String]
  let targets: [Target]
  let age: Int?

  init(word: PracticeWord, age: Int?) {
    self.word = word.text
    pronunciation = word.phones
    targets = [Target(index: word.targetIndex, phone: word.targetPhone)]
    self.age = age
  }
}

nonisolated struct ServiceHealth: Codable, Equatable, Sendable {
  let ok: Bool
  let modelVersion: String?

  enum CodingKeys: String, CodingKey {
    case ok
    case modelVersion = "model_version"
  }
}

nonisolated enum Verdict: String, Codable, Sendable, CaseIterable {
  case correct, substitution, distortion, omission, unsure

  /// A verdict that says something about the sound (everything except unsure).
  var isJudgment: Bool { self != .unsure }
  var isError: Bool { self == .substitution || self == .distortion || self == .omission }

  /// Unknown future values decode as `unsure`: the app never invents a judgment.
  init(from decoder: any Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = Verdict(rawValue: raw) ?? .unsure
  }
}

nonisolated enum QualityReason: String, Codable, Sendable, CaseIterable {
  case noSpeech = "no_speech"
  case tooQuiet = "too_quiet"
  case clipped
  case tooShort = "too_short"
  case tooLong = "too_long"
  case noisy
  case other

  init(from decoder: any Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = QualityReason(rawValue: raw) ?? .other
  }
}

nonisolated enum OverallVerdict: String, Codable, Sendable {
  case correct
  case tryAgain = "try_again"
  case unsure

  init(from decoder: any Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = OverallVerdict(rawValue: raw) ?? .unsure
  }
}

nonisolated struct AnalysisResponse: Codable, Equatable, Sendable {
  struct Quality: Codable, Equatable, Sendable {
    let durationS: Double?
    let speechDetected: Bool?
    let tooQuiet: Bool?
    let clipped: Bool?
    let snrDb: Double?
    let usable: Bool
    let reason: QualityReason?

    enum CodingKeys: String, CodingKey {
      case durationS = "duration_s"
      case speechDetected = "speech_detected"
      case tooQuiet = "too_quiet"
      case clipped
      case snrDb = "snr_db"
      case usable, reason
    }
  }

  struct HeardPhone: Codable, Equatable, Sendable {
    let phone: String
    let start: Double
    let end: Double
    let confidence: Double?
  }

  struct WordMatch: Codable, Equatable, Sendable {
    let score: Double?
    let matched: Bool
  }

  struct TargetResult: Codable, Equatable, Sendable {
    let index: Int
    let expected: String
    let heard: String?
    let verdict: Verdict
    let pattern: String?
    let confidence: Double?
    let start: Double?
    let end: Double?
  }

  let modelVersion: String
  let quality: Quality
  let heard: [HeardPhone]
  let wordMatch: WordMatch?
  let targets: [TargetResult]
  let overall: OverallVerdict

  enum CodingKeys: String, CodingKey {
    case modelVersion = "model_version"
    case quality, heard
    case wordMatch = "word_match"
    case targets, overall
  }

  init(
    modelVersion: String, quality: Quality, heard: [HeardPhone] = [], wordMatch: WordMatch?,
    targets: [TargetResult], overall: OverallVerdict
  ) {
    self.modelVersion = modelVersion
    self.quality = quality
    self.heard = heard
    self.wordMatch = wordMatch
    self.targets = targets
    self.overall = overall
  }

  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    modelVersion = try c.decode(String.self, forKey: .modelVersion)
    quality = try c.decode(Quality.self, forKey: .quality)
    heard = try c.decodeIfPresent([HeardPhone].self, forKey: .heard) ?? []
    wordMatch = try c.decodeIfPresent(WordMatch.self, forKey: .wordMatch)
    targets = try c.decodeIfPresent([TargetResult].self, forKey: .targets) ?? []
    overall = try c.decodeIfPresent(OverallVerdict.self, forKey: .overall) ?? .unsure
  }
}

nonisolated struct ServiceErrorBody: Codable, Sendable {
  let error: String
  let message: String?
}
