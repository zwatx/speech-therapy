import Foundation

/// One S or Z word with its single designated target, as in `cadence-pilot-words/1`.
public struct PilotWord: Codable, Hashable, Sendable {
  public let word: String
  public let pronunciation: [String]
  public let targetIndex: Int
  public let targetPhone: String
  public let position: String

  enum CodingKeys: String, CodingKey {
    case word, pronunciation
    case targetIndex = "target_index"
    case targetPhone = "target_phone"
    case position
  }

  public init(word: String, pronunciation: [String], targetIndex: Int, targetPhone: String, position: String) {
    self.word = word
    self.pronunciation = pronunciation
    self.targetIndex = targetIndex
    self.targetPhone = targetPhone
    self.position = position
  }
}

/// A pre-balanced set of four words for one visit. Visit 1 and visit 2 entries that share a
/// `plan_id` form the pair one child gets.
public struct VisitPlan: Codable, Hashable, Sendable {
  public let planID: String
  public let visit: Int
  public let words: [String]

  enum CodingKeys: String, CodingKey {
    case planID = "plan_id"
    case visit, words
  }
}

/// The frozen word list (`cadence-pilot-words/1`).
public struct PilotWordList: Codable, Sendable {
  public static let schemaID = "cadence-pilot-words/1"

  public let schema: String
  public let listID: String
  public let words: [PilotWord]
  public let visitPlans: [VisitPlan]
  public let guardWords: [PilotWord]
  public let anchorWords: [PilotWord]

  enum CodingKeys: String, CodingKey {
    case schema
    case listID = "list_id"
    case words
    case visitPlans = "visit_plans"
    case guardWords = "guard_words"
    case anchorWords = "anchor_words"
  }

  public enum LoadError: Error, Equatable, CustomStringConvertible {
    case wrongSchema(String)
    case invalid(String)

    public var description: String {
      switch self {
      case .wrongSchema(let s): "Word list schema is \(s), expected \(PilotWordList.schemaID)."
      case .invalid(let s): "Word list is not usable: \(s)."
      }
    }
  }

  /// The small sample bundled with the kit. It is a placeholder, not the frozen pilot list.
  public static func bundledSample() throws -> PilotWordList {
    guard let url = Bundle.module.url(forResource: "sample-wordlist", withExtension: "json") else {
      throw LoadError.invalid("bundled sample missing")
    }
    return try load(from: url)
  }

  public static func load(from url: URL) throws -> PilotWordList {
    let list = try JSONDecoder().decode(PilotWordList.self, from: Data(contentsOf: url))
    try list.validate()
    return list
  }

  /// The checks the kit relies on. The protocol team's validator checks balance as well.
  public func validate() throws {
    guard schema == Self.schemaID else { throw LoadError.wrongSchema(schema) }
    for entry in words + guardWords + anchorWords {
      guard entry.pronunciation.indices.contains(entry.targetIndex),
        entry.pronunciation[entry.targetIndex] == entry.targetPhone,
        ["S", "Z"].contains(entry.targetPhone)
      else { throw LoadError.invalid("bad target for \(entry.word)") }
    }
    guard guardWords.count >= 2 else { throw LoadError.invalid("needs two guard words") }
    let index = Set(words.map(\.word))
    for plan in visitPlans {
      guard plan.words.count == 4, plan.words.allSatisfy(index.contains), [1, 2].contains(plan.visit)
      else { throw LoadError.invalid("bad visit plan \(plan.planID)") }
    }
    let pairs = pairIDs
    guard !pairs.isEmpty else { throw LoadError.invalid("no complete visit-plan pairs") }
    for id in pairs {
      let v1 = Set(plan(id, visit: 1)!.words), v2 = Set(plan(id, visit: 2)!.words)
      guard v1.isDisjoint(with: v2) else { throw LoadError.invalid("plan \(id) repeats a word") }
    }
  }

  /// Plan IDs that have both a visit 1 and a visit 2 entry, sorted.
  public var pairIDs: [String] {
    let grouped = Dictionary(grouping: visitPlans, by: \.planID)
    return grouped.filter { Set($0.value.map(\.visit)) == [1, 2] }.keys.sorted()
  }

  public func plan(_ id: String, visit: Int) -> VisitPlan? {
    visitPlans.first { $0.planID == id && $0.visit == visit }
  }

  public func entry(_ word: String) -> PilotWord? {
    words.first { $0.word == word }
  }

  /// The plan pair for a child: the same for both visits, so no word repeats for that child.
  /// Chosen by a stable hash of the participant code, so it is reproducible from the code alone.
  public func planID(for participantCode: String) -> String {
    let pairs = pairIDs
    return pairs[Int(StableHash.fnv1a64(participantCode) % UInt64(pairs.count))]
  }

  /// The four practice words for this visit, in plan order.
  public func practiceWords(planID: String, visit: Int) -> [PilotWord] {
    plan(planID, visit: visit)?.words.compactMap(entry) ?? []
  }

  /// Anchor words for a visit: with eight or more anchors, visit 1 uses the first four and
  /// visit 2 the next four; otherwise both visits use the first four.
  public func anchors(visit: Int) -> [PilotWord] {
    let start = anchorWords.count >= 8 ? (visit - 1) * 4 : 0
    return Array(anchorWords.dropFirst(start).prefix(4))
  }
}

/// FNV-1a, 64-bit. Stable across launches and platforms, unlike `Hasher`.
enum StableHash {
  static func fnv1a64(_ text: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01B3
    }
    return hash
  }
}
