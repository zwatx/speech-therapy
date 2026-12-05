import Foundation

/// What the child sees and hears after each try. Neutral on purpose: the pilot gives no
/// correctness feedback of any kind, so nothing here may praise or fault how a word sounded.
public enum SessionCopy {
  public static let firstTry = "Tap the button and say the word."
  public static let again = ["Got it! Say it again.", "Thanks! One more time.", "Got it! Say it again."]
  public static let nextWord = "Great job, next word!"
  public static let lastWord = "Great job! That was the last word."
  public static let reask = "Let's try that one again."
  public static let skipped = "OK, let's keep going."
  public static let listening = "Listening…"

  /// Adult-facing hints after an unusable take. They describe the recording, not the child.
  public static let tooQuietHint = "Nothing was heard. Check that the child is close to the phone."
  public static let clippedHint = "The sound was too loud for the mic. Hold the phone a little further away."

  public static var all: [String] {
    [firstTry, nextWord, lastWord, reask, skipped, listening] + again
  }

  /// The message after a take was kept, given how many tries are done and how many there are.
  public static func afterTake(done: Int, of total: Int, isLastBlock: Bool) -> String {
    if done < total { return again[(done - 1) % again.count] }
    return isLastBlock ? lastWord : nextWord
  }
}
