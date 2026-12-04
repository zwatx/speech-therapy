import Foundation

/// A word to say, with the one consonant being practiced in it.
nonisolated struct PracticeWord: Hashable, Codable, Sendable {
  let text: String
  /// CMUdict ARPAbet phones, stress removed (first listed pronunciation).
  let phones: [String]
  /// Index of the practiced consonant in `phones`.
  let targetIndex: Int
  let soundID: String
  let position: WordPosition

  var targetPhone: String { phones[targetIndex] }
  var sound: Sound? { Sounds.sound(id: soundID) }
}

/// The bundled 892-word practice library (CMUdict pronunciations, see PracticeVocabulary).
nonisolated enum WordLibrary {
  /// Every verified sound/position entry, in vocabulary order.
  static let entries: [PracticeWord] = PracticeVocabulary.words.flatMap { word in
    word.targetKeys.compactMap { key -> PracticeWord? in
      let parts = key.split(separator: ":").map(String.init)
      guard parts.count == 2, let sound = Sounds.sound(id: parts[0]),
        let position = WordPosition(rawValue: parts[1]),
        let phones = word.pronunciations.first,
        let index = targetIndex(of: sound.phone, in: phones, at: position)
      else { return nil }
      return PracticeWord(
        text: word.word, phones: phones, targetIndex: index, soundID: sound.id,
        position: position)
    }
  }

  static func words(for soundID: String, position: WordPosition? = nil) -> [PracticeWord] {
    entries.filter { $0.soundID == soundID && (position == nil || $0.position == position) }
  }

  static func word(_ text: String, soundID: String) -> PracticeWord? {
    entries.first { $0.text == text && $0.soundID == soundID }
  }

  /// First, last, or first interior occurrence of `phone`, matching the generator's rule.
  static func targetIndex(of phone: String, in phones: [String], at position: WordPosition)
    -> Int?
  {
    guard !phones.isEmpty else { return nil }
    switch position {
    case .beginning:
      return phones[0] == phone ? 0 : nil
    case .end:
      return phones[phones.count - 1] == phone ? phones.count - 1 : nil
    case .middle:
      guard phones.count > 2 else { return nil }
      return (1..<(phones.count - 1)).first { phones[$0] == phone }
    }
  }

  /// The longest words (in phones) to offer by age. Short words are also the concrete,
  /// picturable ones in this library; abstract words ("reason", "measure") are longer.
  static func maxPhones(forAge age: Int?) -> Int {
    switch age ?? 8 {
    case ...7: 4
    case 8...9: 5
    default: 6
    }
  }

  /// Ten-ish words for a session: starts with the easiest position for the sound, then mixes
  /// in the others. Younger children get shorter words and, first, the sound's picture
  /// words ("ball", "rabbit"). Deterministic for a given generator.
  static func sessionWords(
    for soundID: String, count: Int, age: Int? = nil,
    using generator: inout some RandomNumberGenerator
  ) -> [PracticeWord] {
    let limit = maxPhones(forAge: age)
    func pool(_ position: WordPosition) -> [PracticeWord] {
      let all = words(for: soundID, position: position)
      let fitting = all.filter { $0.phones.count <= limit }
      let roomier = all.filter { $0.phones.count <= limit + 1 }
      let chosen = fitting.count >= 3 ? fitting : roomier.count >= 3 ? roomier : all
      return chosen.shuffled(using: &generator)
    }
    var pools = WordPosition.allCases.map(pool).filter { !$0.isEmpty }
    // Most sounds are easiest at the start of a word; NG and ZH never start an English word.
    pools.sort { $0.first!.position.order < $1.first!.position.order }
    var picked: [PracticeWord] = []
    var seen: Set<String> = []
    var cursors = Array(repeating: 0, count: pools.count)
    func take(from p: Int) {
      while cursors[p] < pools[p].count {
        let word = pools[p][cursors[p]]
        cursors[p] += 1
        if seen.insert(word.text).inserted {
          picked.append(word)
          return
        }
      }
    }
    // Young children start with the sound's picture words.
    if (age ?? 8) <= 7 {
      for text in Sounds.starters[soundID] ?? [] where picked.count < count {
        if let word = entries.first(where: { $0.text == text && $0.soundID == soundID }),
          seen.insert(word.text).inserted
        {
          picked.append(word)
        }
      }
    }
    // One extra word from the easiest position so a session opens gently, then alternate.
    if !pools.isEmpty { take(from: 0) }
    while picked.count < count, zip(cursors, pools).contains(where: { $0 < $1.count }) {
      for p in pools.indices where picked.count < count { take(from: p) }
    }
    return picked
  }
}

nonisolated extension WordPosition {
  fileprivate var order: Int {
    switch self {
    case .beginning: 0
    case .middle: 1
    case .end: 2
    }
  }
}

/// A small seeded generator so tests and sessions can be reproduced.
nonisolated struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64
  init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

  mutating func next() -> UInt64 {
    // SplitMix64
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
