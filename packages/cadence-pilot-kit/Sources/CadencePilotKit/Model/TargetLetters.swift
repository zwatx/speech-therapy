import Foundation

/// Finds the letters that spell a word's S or Z target, so the word can be shown with them
/// highlighted. Adapted from the app's `Spelling`. English spelling is irregular; when no
/// match is found the word is shown without a highlight.
public enum TargetLetters {
  static let spellings: [String: [String]] = [
    "S": ["ss", "sc", "s", "c", "z"],
    "Z": ["zz", "z", "s", "x"],
  ]

  /// Character offsets of the target letters in `word.word`, or nil when unsure.
  public static func range(in word: PilotWord) -> Range<Int>? {
    let text = word.word.lowercased()
    guard text.count == word.word.count, let options = spellings[word.targetPhone] else { return nil }
    let chars = Array(text)
    func matches(_ option: String, at i: Int) -> Bool {
      let o = Array(option)
      return i >= 0 && i + o.count <= chars.count && Array(chars[i..<i + o.count]) == o
    }
    switch word.position {
    case "initial":
      return options.first { matches($0, at: 0) }.map { 0..<$0.count }
    case "final":
      // Allow a silent final "e" ("cheese", "nose").
      for end in [chars.count, chars.last == "e" ? chars.count - 1 : nil].compactMap({ $0 }) {
        if let option = options.first(where: { end - $0.count > 0 && matches($0, at: end - $0.count) }) {
          return (end - option.count)..<end
        }
      }
      return nil
    default:
      // First match that neither starts nor ends the word.
      for i in 1..<max(chars.count, 1) {
        if let option = options.first(where: { matches($0, at: i) && i + $0.count < chars.count }) {
          return i..<(i + option.count)
        }
      }
      return nil
    }
  }
}
