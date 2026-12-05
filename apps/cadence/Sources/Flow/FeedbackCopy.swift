import Foundation

/// Child-facing words for one try's outcome. Every sentence maps to something the service
/// actually reported; when it reported nothing, the copy says so.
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
      let lines = ["Sounding clear!", "Yes! A clear \(name).", "That \(name) was clear!"]
      headline = lines[abs(variant) % lines.count]
      detail = nil
      tip = nil

    case .tryAgain(let feedback):
      // Name what was heard only when the service names a validated pattern (contract v1.1);
      // otherwise just invite another go. An error reads as "try again", never "wrong".
      if let named = Self.namedSubstitute(feedback, word: word) {
        if let heard = Spelling.heardSpelling(of: word, heardPhone: feedback.heardPhone) {
          headline = "That sounded like “\(heard).”"
          detail = "The \(name) came out as \(Self.article(named.name)) \(named.name)."
        } else {
          headline = "The \(name) came out more like \(Self.article(named.name)) \(named.name)."
          detail = nil
        }
      } else {
        headline = "Let’s try the \(name) again."
        detail = "Listen first, then have another go."
      }
      tip = SoundGuides.tip(
        for: word.soundID, verdict: feedback.verdict, pattern: feedback.pattern,
        heardPhone: feedback.heardPhone)

    case .unsure:
      // The positive-only service answers this for most tries that aren't clearly right,
      // and for some that are. It says what the listener couldn't do, never that the child
      // was wrong, and offers the usual cue as a reminder rather than a correction.
      headline = "I couldn’t hear a clear \(name) that time."
      detail = "That’s OK. Try once more or go on."
      tip = SoundGuides.guide(for: word.soundID).howTo

    case .notCaught(let reason):
      headline = "Didn’t catch that."
      detail = Self.retryAdvice(reason)
      tip = nil

    case .differentWord:
      // Children who are still working on a sound are matched less often, so this must
      // never sound like "you said the wrong word".
      headline = "I couldn’t match that to “\(word.text).”"
      detail = "Listen first, then try again."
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

  /// The substitute sound, when the service named both what it heard and the pattern, and
  /// what it heard is a different consonant from the target.
  static func namedSubstitute(_ feedback: TryOutcome.Feedback, word: PracticeWord) -> Sound? {
    guard feedback.verdict == .substitution, feedback.pattern != nil,
      let heard = feedback.heardPhone.flatMap(Sounds.sound(phone:)),
      heard.phone != word.targetPhone
    else { return nil }
    return heard
  }

  /// "an" before letter names that start with a vowel sound when spoken (F, H, L, M, N, S…).
  private static func article(_ letterName: String) -> String {
    guard let first = letterName.first else { return "a" }
    return "AEFHILMNORSX".contains(first) ? "an" : "a"
  }
}

/// Grown-up-facing words about a finished sound check. "Clear" is the reliable answer; a
/// sound that wasn't confirmed is "not clear yet", never wrong.
nonisolated enum CheckCopy {
  /// What the check can honestly say about one sound that wasn't confirmed clear.
  static func line(for item: SoundCheckRecord.Item) -> String {
    let name = Sounds.sound(id: item.soundID)?.name ?? "sound"
    switch item.finding {
    case .workOn:
      if let word = WordLibrary.word(item.word, soundID: item.soundID),
        let heard = Spelling.namedRespelling(
          of: word, verdict: item.verdict, heardPhone: item.heardPhone, pattern: item.pattern)
      {
        return "“\(item.word)” sounded like “\(heard)”"
      }
      return "Might need practice, in “\(item.word)”"
    case .couldNotTell where item.wasSkipped:
      return "Skipped “\(item.word)”"
    case .couldNotTell where item.unmatched == true:
      return "We couldn’t make out “\(item.word)” yet"
    case .couldNotTell:
      return "We couldn’t hear a clear \(name) in “\(item.word)” yet"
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
