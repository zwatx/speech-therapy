import Foundation

/// Child-facing words for one try's outcome. Every sentence maps to something the service
/// actually reported; when it reported nothing, the copy says so. Positive-only: a try is
/// clear or not clear yet, and the copy never names what was heard instead.
nonisolated struct FeedbackCopy: Equatable, Sendable {
  let headline: String
  let detail: String?
  let tip: String?

  /// Everything, in reading order, for reading aloud.
  var spoken: String { [headline, detail, tip].compactMap { $0 }.joined(separator: " ") }

  init(outcome: TryOutcome, word: PracticeWord, variant: Int = 0) {
    let sound = word.sound
    let name = sound?.name ?? "sound"
    switch outcome {
    case .clear:
      // "Clear" is the service's most reliable answer, so it gets the warmest words.
      let lines = ["Nice one!", "Yes! A clear \(name).", "That \(name) was clear!"]
      headline = lines[abs(variant) % lines.count]
      detail = nil
      tip = nil

    case .tryAgain:
      // An error verdict reads as an invitation to another go, never "wrong", and never names
      // what was heard, even when the service does. The tip is the sound's usual placement
      // cue: the pattern-specific tips describe the error ("That came out like F").
      headline = "Let’s try the \(name) again."
      detail = "Tap Hear it, then have another go."
      tip = SoundGuides.guide(for: word.soundID).howTo

    case .unsure:
      // The positive-only service answers this for most tries that aren't clearly right,
      // and for some that are. Short and neutral: never that the child was wrong.
      headline = "Not clear yet."
      detail = "One more go, or tap Next."
      tip = nil

    case .notCaught(let reason):
      headline = "Didn’t catch that."
      detail = Self.retryAdvice(reason)
      tip = nil

    case .differentWord:
      // Children who are still working on a sound are matched less often, so this must
      // never sound like "you said the wrong word".
      headline = "Hmm, I didn’t hear “\(word.text)”."
      detail = "Tap Hear it, then try again."
      tip = nil

    case .noFeedback:
      headline = "Feedback is off right now."
      detail = "Play it back and compare it with the example."
      tip = nil
    }
  }

  static func retryAdvice(_ reason: QualityReason) -> String {
    switch reason {
    case .noSpeech: "Say the word while the microphone is on."
    case .tooQuiet: "A little quiet. Hold the phone closer."
    case .clipped: "A bit loud. Hold the phone farther away."
    case .tooShort: "Say the whole word before you stop."
    case .tooLong: "Stop right after the word."
    case .noisy: "It’s noisy here. Try somewhere quieter."
    case .other: "Let’s try that one again."
    }
  }
}

/// Grown-up-facing words about a finished sound check. "Clear" is the reliable answer; a
/// sound that wasn't confirmed is "not clear yet", never wrong.
nonisolated enum CheckCopy {
  /// What the check can honestly say about one sound that wasn't confirmed clear.
  static func line(for item: SoundCheckRecord.Item) -> String {
    switch item.finding {
    // Which word, nothing more: the line never names what was heard or calls it wrong.
    case .couldNotTell where item.wasSkipped:
      return "Skipped “\(item.word)”"
    case .workOn, .couldNotTell:
      return "In “\(item.word)”"
    case .clear:
      return "Clear in “\(item.word)”"
    }
  }

  /// A compact line for the sound check card: "Dec 4 · 8 clear, 4 not yet".
  static func shortSummary(_ check: SoundCheckRecord) -> String {
    let date = check.date.formatted(.dateTime.month(.abbreviated).day())
    let clear = check.clearItems.count
    let notYet = check.notYetClear.count
    let found = notYet == 0 ? "all clear" : "\(clear) clear, \(notYet) not yet"
    return "\(date) · \(found)"
  }

  /// The line under "Sound check" on Home.
  static func homeSummary(_ check: SoundCheckRecord) -> String {
    let date = check.date.formatted(.dateTime.month(.wide).day())
    let clear = check.clearItems.count
    let notYet = check.notYetClear.count
    let found =
      if notYet == 0 {
        "every sound came through clearly"
      } else if clear == 0 {
        "no clear sounds yet"
      } else {
        "\(clear) clear, \(notYet) not clear yet"
      }
    return "Last checked \(date): \(found)."
  }
}
