import Foundation

/// Where a target consonant sits in a word: the first phone, an interior phone, or the last.
nonisolated enum WordPosition: String, Codable, CaseIterable, Sendable {
  case beginning, middle, end

  /// Plain phrase used after a sound name: "R at the start".
  var phrase: String {
    switch self {
    case .beginning: "at the start"
    case .middle: "in the middle"
    case .end: "at the end"
    }
  }
}

/// One of the 24 consonant sounds Cadence practices.
nonisolated struct Sound: Identifiable, Hashable, Sendable {
  /// Stable key shared with the word library ("r", "sh", "voiced-th").
  let id: String
  /// CMUdict ARPAbet phone without stress ("R", "SH", "DH").
  let phone: String
  /// What a child sees: the usual spelling, set in serif ("r", "sh", "th").
  let letters: String
  /// How the sound is named in sentences ("R", "SH", "TH").
  let name: String
  /// A word that makes the sound obvious, shown beside the letters.
  let example: String
  /// Disambiguates sounds that share letters ("as in feather").
  let note: String?

  /// "the R sound", or "the TH sound (as in feather)".
  var spokenName: String { "the \(name) sound" }

  var title: String {
    if let note { "\(name) sound, \(note)" } else { "\(name) sound" }
  }
}

nonisolated enum Sounds {
  static let all: [Sound] = [
    Sound(id: "b", phone: "B", letters: "b", name: "B", example: "ball", note: nil),
    Sound(id: "p", phone: "P", letters: "p", name: "P", example: "pig", note: nil),
    Sound(id: "m", phone: "M", letters: "m", name: "M", example: "moon", note: nil),
    Sound(id: "t", phone: "T", letters: "t", name: "T", example: "tiger", note: nil),
    Sound(id: "d", phone: "D", letters: "d", name: "D", example: "dog", note: nil),
    Sound(id: "n", phone: "N", letters: "n", name: "N", example: "nose", note: nil),
    Sound(id: "k", phone: "K", letters: "k", name: "K", example: "key", note: nil),
    Sound(id: "g", phone: "G", letters: "g", name: "G", example: "goat", note: nil),
    Sound(id: "f", phone: "F", letters: "f", name: "F", example: "fish", note: nil),
    Sound(id: "v", phone: "V", letters: "v", name: "V", example: "van", note: nil),
    Sound(id: "s", phone: "S", letters: "s", name: "S", example: "sun", note: nil),
    Sound(id: "z", phone: "Z", letters: "z", name: "Z", example: "zoo", note: nil),
    Sound(id: "sh", phone: "SH", letters: "sh", name: "SH", example: "ship", note: nil),
    Sound(id: "ch", phone: "CH", letters: "ch", name: "CH", example: "chair", note: nil),
    Sound(id: "j", phone: "JH", letters: "j", name: "J", example: "juice", note: nil),
    Sound(id: "l", phone: "L", letters: "l", name: "L", example: "leaf", note: nil),
    Sound(id: "r", phone: "R", letters: "r", name: "R", example: "rabbit", note: nil),
    Sound(id: "w", phone: "W", letters: "w", name: "W", example: "wing", note: nil),
    Sound(id: "y", phone: "Y", letters: "y", name: "Y", example: "yarn", note: nil),
    Sound(id: "h", phone: "HH", letters: "h", name: "H", example: "house", note: nil),
    Sound(id: "th", phone: "TH", letters: "th", name: "TH", example: "thumb", note: "as in thumb"),
    Sound(
      id: "voiced-th", phone: "DH", letters: "th", name: "TH", example: "feather",
      note: "as in feather"),
    Sound(id: "ng", phone: "NG", letters: "ng", name: "NG", example: "ring", note: nil),
    Sound(id: "zh", phone: "ZH", letters: "zh", name: "ZH", example: "treasure", note: nil),
  ]

  private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
  private static let byPhone = Dictionary(uniqueKeysWithValues: all.map { ($0.phone, $0) })

  static func sound(id: String) -> Sound? { byID[id] }

  /// The consonant sound for an ARPAbet phone, or nil for vowels and unknown phones.
  static func sound(phone: String) -> Sound? { byPhone[phone.uppercased()] }

  /// Concrete, picturable words per sound (carried over from the old app's starter words).
  static let starters: [String: [String]] = [
    "b": ["ball", "boat", "bee"], "p": ["pig", "pear", "pie"], "m": ["moon", "mouse", "milk"],
    "t": ["tiger", "toe", "tent"], "d": ["dog", "duck", "door"], "n": ["nest", "nose", "net"],
    "k": ["cat", "key", "kite"], "g": ["goat", "gate", "gum"], "f": ["fish", "fan", "feet"],
    "v": ["van", "vase", "vest"], "s": ["sun", "sock", "soap"], "z": ["zebra", "zipper", "zoo"],
    "sh": ["ship", "shoe", "shell"], "ch": ["chair", "cheese", "chick"],
    "j": ["juice", "jam", "jacket"], "l": ["leaf", "lion", "lamp"], "r": ["rabbit", "rain", "ring"],
    "w": ["web", "wing", "wagon"], "y": ["yarn", "yo-yo", "yogurt"],
    "h": ["hat", "horse", "house"], "th": ["thumb", "thorn", "thread"],
    "voiced-th": ["feather", "weather", "mother"], "ng": ["ring", "wing", "king"],
    "zh": ["treasure", "measure", "television"],
  ]

  /// Twelve sounds that children most often need help with, in an easy-to-hard order.
  /// The sound check asks for one word per sound.
  static let checkWords: [(soundID: String, word: String)] = [
    ("k", "key"), ("g", "goat"), ("f", "fish"), ("v", "van"),
    ("s", "sun"), ("z", "zoo"), ("sh", "ship"), ("ch", "chair"),
    ("j", "juice"), ("l", "leaf"), ("r", "rabbit"), ("th", "thumb"),
  ]
}
