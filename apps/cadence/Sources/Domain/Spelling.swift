import Foundation

/// Finds the letters that spell a word's target sound, so the word can be shown with the
/// sound highlighted and a heard substitution can be spelled ("rabbit" heard with W → "wabbit").
/// English spelling is irregular; when no spelling is found the caller shows no highlight.
nonisolated enum Spelling {
  /// Common spellings per ARPAbet consonant, longest first so "tch" wins over "t".
  static let spellings: [String: [String]] = [
    "B": ["bb", "b"],
    "P": ["pp", "p"],
    "M": ["mm", "mb", "m"],
    "T": ["tt", "t"],
    "D": ["dd", "d"],
    "N": ["kn", "gn", "nn", "n"],
    "K": ["ck", "ch", "k", "c", "q"],
    "G": ["gg", "gu", "gh", "g"],
    "F": ["ff", "ph", "gh", "f"],
    "V": ["v"],
    "S": ["ss", "sc", "s", "c"],
    "Z": ["zz", "z", "s", "x"],
    "SH": ["sh", "ti", "ci", "ch", "s"],
    "CH": ["tch", "ch", "t"],
    "JH": ["dge", "dg", "j", "g"],
    "L": ["ll", "l"],
    "R": ["wr", "rh", "rr", "r"],
    "W": ["wh", "w"],
    "Y": ["y"],
    "HH": ["wh", "h"],
    "TH": ["th"],
    "DH": ["th"],
    "NG": ["ng", "n"],
    "ZH": ["s", "g", "z"],
  ]

  /// Simple spelling used when writing out what a child said instead.
  static let plainSpelling: [String: String] = [
    "B": "b", "P": "p", "M": "m", "T": "t", "D": "d", "N": "n", "K": "k", "G": "g",
    "F": "f", "V": "v", "S": "s", "Z": "z", "SH": "sh", "CH": "ch", "JH": "j", "L": "l",
    "R": "r", "W": "w", "Y": "y", "HH": "h", "TH": "th", "DH": "th", "NG": "ng", "ZH": "zh",
  ]

  /// Character offsets in `word.text` of the letters that spell its target sound, or nil
  /// when unsure.
  static func targetLetters(in word: PracticeWord) -> Range<Int>? {
    let text = word.text.lowercased()
    guard let range = stringRange(in: word, text: text) else { return nil }
    return text.distance(from: text.startIndex, to: range.lowerBound)
      ..< text.distance(from: text.startIndex, to: range.upperBound)
  }

  private static func stringRange(in word: PracticeWord, text: String) -> Range<String.Index>? {
    guard text.count == word.text.count, let options = spellings[word.targetPhone] else {
      return nil
    }
    switch word.position {
    case .beginning:
      return options.lazy.compactMap { option in
        text.hasPrefix(option) ? text.startIndex..<text.index(text.startIndex, offsetBy: option.count) : nil
      }.first
    case .end:
      // Allow a silent final "e" ("cake", "cheese"): the sound ends before it.
      for stem in [text, text.hasSuffix("e") ? String(text.dropLast()) : nil].compactMap({ $0 }) {
        if let option = options.first(where: { stem.hasSuffix($0) && stem.count > $0.count }) {
          let end = text.index(text.startIndex, offsetBy: stem.count)
          return text.index(end, offsetBy: -option.count)..<end
        }
      }
      return nil
    case .middle:
      // First match that neither starts the word nor finishes it.
      var index = text.index(after: text.startIndex)
      while index < text.endIndex {
        for option in options where text[index...].hasPrefix(option) {
          let end = text.index(index, offsetBy: option.count)
          if end < text.endIndex { return index..<end }
        }
        index = text.index(after: index)
      }
      return nil
    }
  }

  /// The word as the child said it, e.g. "wabbit", or nil when it can't be written plainly
  /// or the result would be a rude or embarrassing word. Callers then fall back to a
  /// descriptive sentence ("The S came out more like an SH.").
  static func heardSpelling(of word: PracticeWord, heardPhone: String?) -> String? {
    guard let respelling = rawRespelling(of: word, heardPhone: heardPhone),
      !SpellingSafety.isBlocked(respelling)
    else { return nil }
    return respelling
  }

  /// A respelling to show for a try, only when the service named both what it heard and a
  /// validated pattern (contract v1.1), the heard sound differs from the target, and the
  /// result is safe to show. Otherwise nil: say "let's try again" instead.
  static func namedRespelling(
    of word: PracticeWord, verdict: Verdict?, heardPhone: String?, pattern: String?
  ) -> String? {
    guard verdict == .substitution, pattern != nil, let heardPhone,
      let heard = Sounds.sound(phone: heardPhone), heard.phone != word.targetPhone
    else { return nil }
    return heardSpelling(of: word, heardPhone: heardPhone)
  }

  /// The respelling before the safety check. Internal so tests can show the check matters.
  static func rawRespelling(of word: PracticeWord, heardPhone: String?) -> String? {
    guard let letters = targetLetters(in: word) else { return nil }
    let replacement: String
    if let heardPhone {
      guard let plain = plainSpelling[heardPhone.uppercased()] else { return nil }
      replacement = plain
    } else {
      replacement = ""
    }
    var characters = Array(word.text)
    characters.replaceSubrange(letters, with: replacement)
    let result = String(characters)
    return result.isEmpty || result == word.text ? nil : result
  }
}

/// Words a respelling must never show a child. Conservative on purpose: a blocked
/// respelling only means the app uses a plain sentence instead.
nonisolated enum SpellingSafety {
  /// Blocked when the respelling is exactly one of these.
  static let exact: Set<String> = [
    "ass", "arse", "tit", "tits", "titty", "cum", "hoe", "ho", "sex", "sexy", "gay", "homo",
    "butt", "bum", "poo", "poop", "pee", "wee", "fart", "hell", "damn", "dam", "crap", "wino",
    "drunk", "booze", "beer", "nude", "nudes", "boob", "boobs", "booby", "kill", "die", "dead",
    "rape", "anal", "anus", "nazi", "spic", "kike", "gook", "coon", "wop", "dyke", "fag",
    "shag", "turd", "puke", "barf", "snot", "prick", "pecker", "willy", "knob", "nob", "nut",
    "nuts", "sperm", "semen", "horny", "hump", "screw", "suck", "sucks", "bra", "pis", "pus",
    "jew", "jap", "paki", "chav", "slag", "tart", "twit", "git", "sod", "bloody", "bugger",
    "bollock", "bollocks", "spaz", "retard", "moron", "idiot", "stupid", "dumb", "fat", "ugly",
    "hate", "gun", "guns", "drug", "drugs", "weed", "pot", "dope", "meth", "smack", "crack",
    "coke", "hooker", "pimp", "porn", "porno", "dick", "dicks", "cock", "cocks", "shit",
  ]

  /// Blocked when the respelling contains one of these anywhere.
  static let stems: [String] = [
    "shit", "fuck", "fuk", "phuk", "cunt", "cock", "dick", "piss", "nigg", "nigr", "fagg",
    "slut", "whore", "bitch", "twat", "wank", "jizz", "porn", "penis", "vagin", "dildo",
    "boob", "tits", "rape", "bastard", "asshole", "arsehole", "pussy", "faggot", "tranny",
    "testic", "orgasm", "erect", "condom", "sperm", "horny", "nazi",
  ]

  /// Blocked when the respelling starts with one of these ("assy", "titty").
  static let prefixes: [String] = ["ass", "tit", "cum", "poo", "fart", "butt", "sex", "nud"]

  static func isBlocked(_ word: String) -> Bool {
    let w = word.lowercased().filter(\.isLetter)
    if exact.contains(w) { return true }
    if stems.contains(where: w.contains) { return true }
    return prefixes.contains(where: w.hasPrefix)
  }
}
