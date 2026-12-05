import Foundation

// The export manifest, `cadence-pilot-export/1`, field for field as in PILOT-SCHEMA.md.
// `encoded()` writes keys in the schema's order (see ManifestJSON.swift); Codable decodes.

public enum Stratum: String, Codable, CaseIterable, Sendable {
  case natural, enriched
}

public enum Administrator: String, Codable, CaseIterable, Sendable {
  case slp = "SLP"
  case parent
}

public enum BlockStatus: String, Codable, Sendable {
  case complete, incomplete, refused
}

public enum AttemptStatus: String, Codable, Sendable {
  case recorded, skipped
  case retryUnusable = "retry_unusable"
}

public enum BlockKind: String, Codable, Sendable {
  case practice, anchor
}

public enum GuardType: String, Codable, Sendable {
  case wrongWord = "wrong_word"
  case quietRoom = "quiet_room"
  case clap
}

public struct Attempt: Codable, Equatable, Sendable {
  public var attemptID: String
  public var n: Int
  /// `audio/<attempt_id>.wav`, or nil for a skipped try.
  public var file: String?
  public var durationS: Double?
  public var status: AttemptStatus

  enum CodingKeys: String, CodingKey {
    case attemptID = "attempt_id"
    case n, file
    case durationS = "duration_s"
    case status
  }

  public init(attemptID: String, n: Int, file: String?, durationS: Double?, status: AttemptStatus) {
    self.attemptID = attemptID
    self.n = n
    self.file = file
    self.durationS = durationS
    self.status = status
  }

  // Explicit nulls for a skipped try, so every attempt has the same keys.
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(attemptID, forKey: .attemptID)
    try c.encode(n, forKey: .n)
    try c.encode(file, forKey: .file)
    try c.encode(durationS, forKey: .durationS)
    try c.encode(status, forKey: .status)
  }
}

public struct Block: Codable, Equatable, Sendable {
  public var blockID: String
  public var kind: BlockKind
  public var word: String
  public var pronunciation: [String]
  public var targetIndex: Int
  public var targetPhone: String
  public var position: String
  public var status: BlockStatus
  public var attempts: [Attempt]

  enum CodingKeys: String, CodingKey {
    case blockID = "block_id"
    case kind, word, pronunciation
    case targetIndex = "target_index"
    case targetPhone = "target_phone"
    case position, status, attempts
  }

  public init(blockID: String, kind: BlockKind, word: PilotWord, status: BlockStatus = .incomplete, attempts: [Attempt] = []) {
    self.blockID = blockID
    self.kind = kind
    self.word = word.word
    pronunciation = word.pronunciation
    targetIndex = word.targetIndex
    targetPhone = word.targetPhone
    position = word.position
    self.status = status
    self.attempts = attempts
  }

  public var pilotWord: PilotWord {
    PilotWord(word: word, pronunciation: pronunciation, targetIndex: targetIndex, targetPhone: targetPhone, position: position)
  }
}

public struct GuardTrial: Codable, Equatable, Sendable {
  public var guardID: String
  public var type: GuardType
  public var promptedWord: String
  public var pronunciation: [String]
  public var targetIndex: Int
  public var targetPhone: String
  /// What the adult asks the child to say instead (wrong-word trials only).
  public var spokenWord: String?
  public var file: String?
  public var status: AttemptStatus

  enum CodingKeys: String, CodingKey {
    case guardID = "guard_id"
    case type
    case promptedWord = "prompted_word"
    case pronunciation
    case targetIndex = "target_index"
    case targetPhone = "target_phone"
    case spokenWord = "spoken_word"
    case file, status
  }

  public init(guardID: String, type: GuardType, prompted: PilotWord, spokenWord: String?, file: String? = nil, status: AttemptStatus = .skipped) {
    self.guardID = guardID
    self.type = type
    promptedWord = prompted.word
    pronunciation = prompted.pronunciation
    targetIndex = prompted.targetIndex
    targetPhone = prompted.targetPhone
    self.spokenWord = spokenWord
    self.file = file
    self.status = status
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(guardID, forKey: .guardID)
    try c.encode(type, forKey: .type)
    try c.encode(promptedWord, forKey: .promptedWord)
    try c.encode(pronunciation, forKey: .pronunciation)
    try c.encode(targetIndex, forKey: .targetIndex)
    try c.encode(targetPhone, forKey: .targetPhone)
    try c.encode(spokenWord, forKey: .spokenWord)
    try c.encode(file, forKey: .file)
    try c.encode(status, forKey: .status)
  }
}

public struct ConsentRecord: Codable, Equatable, Sendable {
  public var parentConsentVersion: String
  public var childAssent: Bool
  public var administeredBy: Administrator

  enum CodingKeys: String, CodingKey {
    case parentConsentVersion = "parent_consent_version"
    case childAssent = "child_assent"
    case administeredBy = "administered_by"
  }
}

public struct ExportManifest: Codable, Equatable, Sendable {
  public static let schemaID = "cadence-pilot-export/1"
  public static let defaultStudyID = "cadence-sz-pilot-1"

  public var schema = ExportManifest.schemaID
  public var studyID: String
  public var participantCode: String
  public var visit: Int
  public var stratum: Stratum
  public var ageYears: Int
  public var ageBand: String
  public var sessionDate: String
  public var appBuild: String
  public var deviceModel: String
  public var wordlistID: String
  public var visitPlanID: String
  public var consent: ConsentRecord
  public var blocks: [Block]
  public var guards: [GuardTrial]
  public var anchors: [Block]
  public var notes: String

  enum CodingKeys: String, CodingKey {
    case schema
    case studyID = "study_id"
    case participantCode = "participant_code"
    case visit, stratum
    case ageYears = "age_years"
    case ageBand = "age_band"
    case sessionDate = "session_date"
    case appBuild = "app_build"
    case deviceModel = "device_model"
    case wordlistID = "wordlist_id"
    case visitPlanID = "visit_plan_id"
    case consent, blocks, guards, anchors, notes
  }

  public static func ageBand(for age: Int) -> String { age <= 8 ? "6-8" : "9-12" }

  /// `cadence-pilot-<code>-v<visit>-<YYYYMMDD>`: the export folder and the on-device visit folder.
  public var folderName: String {
    "cadence-pilot-\(participantCode)-v\(visit)-\(sessionDate.replacingOccurrences(of: "-", with: ""))"
  }

  /// Every attempt ID in this visit starts with this.
  public var idPrefix: String { "\(participantCode)-v\(visit)-" }

  /// The manifest as written to `manifest.json`: UTF-8, keys in schema order.
  public func encoded() throws -> Data {
    Data((json.render() + "\n").utf8)
  }
}
