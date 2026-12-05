import Foundation

/// A random participant code: `P-` and four characters with no look-alikes (no 0, 1, I, L, O).
public enum ParticipantCode {
  public static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

  public static func generate() -> String {
    var generator = SystemRandomNumberGenerator()
    return generate(using: &generator)
  }

  public static func generate<G: RandomNumberGenerator>(using generator: inout G) -> String {
    "P-" + String((0..<4).map { _ in alphabet.randomElement(using: &generator)! })
  }

  /// Uppercases and trims what an adult typed, and adds the `P-` prefix if they left it out.
  public static func normalize(_ input: String) -> String {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    if text.count == 4, !text.contains("-") { return "P-" + text }
    return text
  }

  public static func isValid(_ code: String) -> Bool {
    let chars = Array(code)
    return chars.count == 6 && chars[0] == "P" && chars[1] == "-"
      && chars[2...].allSatisfy(alphabet.contains)
  }
}
