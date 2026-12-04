import SwiftUI

/// The practice word, large in serif, with the letters for the target sound in color.
struct PracticeWordText: View {
  let word: PracticeWord
  let highlight: Color
  @ScaledMetric private var size: CGFloat

  init(word: PracticeWord, highlight: Color = Theme.accent, size: CGFloat = 64) {
    self.word = word
    self.highlight = highlight
    _size = ScaledMetric(wrappedValue: size, relativeTo: size > 30 ? .largeTitle : .title3)
  }

  var body: some View {
    Text(attributed)
      .font(.system(size: size, weight: .regular, design: .serif))
      .foregroundStyle(Theme.ink)
      .lineLimit(1)
      .minimumScaleFactor(0.4)
      .accessibilityLabel(word.text)
      .accessibilityAddTraits(.isHeader)
  }

  private var attributed: AttributedString {
    var text = AttributedString(word.text)
    guard let letters = Spelling.targetLetters(in: word) else { return text }
    let chars = text.characters
    guard letters.upperBound <= chars.count else { return text }
    let lower = chars.index(chars.startIndex, offsetBy: letters.lowerBound)
    let upper = chars.index(chars.startIndex, offsetBy: letters.upperBound)
    text[lower..<upper].foregroundColor = highlight
    return text
  }
}

/// A sound's letters in serif ("r", "sh"), used as the sound's mark throughout the app.
struct SoundMark: View {
  let sound: Sound
  var style: Font.TextStyle = .title
  var color: Color = Theme.accent

  var body: some View {
    Text(sound.letters)
      .font(.serif(style, weight: .regular))
      .foregroundStyle(color)
      .accessibilityHidden(true)
  }
}

/// One mark per try in a session. Shape as well as color tells them apart: a filled green
/// dot for clear, a thick ochre ring for try again, a dashed ring for not clear yet, a short dash
/// for no feedback, and a hairline ring for tries still to come.
struct TryDots: View {
  let outcomes: [TryOutcome]
  let goal: Int
  var size: CGFloat = 9

  var body: some View {
    HStack(spacing: size * 0.67) {
      ForEach(0..<goal, id: \.self) { index in
        dot(index < outcomes.count ? outcomes[index] : nil)
          .frame(width: size, height: size)
      }
    }
    .accessibilityElement()
    .accessibilityLabel(accessibilityText)
  }

  private var accessibilityText: String {
    let tally = outcomes.reduce(into: PracticeSession.Tally()) { tally, outcome in
      switch outcome {
      case .clear: tally.clear += 1
      case .tryAgain: tally.tryAgain += 1
      case .unsure: tally.unsure += 1
      case .noFeedback: tally.withoutFeedback += 1
      case .notCaught, .differentWord: break
      }
    }
    let done = outcomes.count >= goal
    let position = done ? "\(goal) tries done" : "Try \(outcomes.count + 1) of \(goal)"
    var parts: [String] = []
    if tally.clear > 0 { parts.append("\(tally.clear) clear") }
    if tally.tryAgain > 0 { parts.append("\(tally.tryAgain) to try again") }
    if tally.unsure > 0 { parts.append("\(tally.unsure) not clear yet") }
    if tally.withoutFeedback > 0 { parts.append("\(tally.withoutFeedback) without feedback") }
    return parts.isEmpty ? position : "\(position). " + parts.joined(separator: ", ") + "."
  }

  @ViewBuilder
  private func dot(_ outcome: TryOutcome?) -> some View {
    switch outcome {
    case .clear?: Circle().fill(Theme.clear)
    case .tryAgain?: Circle().strokeBorder(Theme.again, lineWidth: 3)
    case .unsure?:
      Circle().strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 1.25, dash: [2, 2]))
    case .noFeedback?: Capsule().fill(Theme.muted).frame(height: 2.5)
    default: Circle().strokeBorder(Theme.faint.opacity(0.7), lineWidth: 1.25)
    }
  }
}

/// Recent verdicts for a sound, newest on the right.
struct VerdictStrip: View {
  let verdicts: [Verdict]  // newest first

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(verdicts.reversed().enumerated()), id: \.offset) { _, verdict in
        Group {
          switch verdict {
          case .correct: Circle().fill(Theme.clear)
          case .unsure:
            Circle().strokeBorder(Theme.muted, style: StrokeStyle(lineWidth: 1, dash: [1.5, 1.5]))
          default: Circle().strokeBorder(Theme.again, lineWidth: 2.25)
          }
        }
        .frame(width: 7, height: 7)
      }
    }
    .accessibilityHidden(true)
  }
}

/// Reads instructions or feedback aloud for children who are still learning to read.
struct ReadAloudButton: View {
  @Environment(AppModel.self) private var app
  let text: String
  var label = "Read it to me"
  var disabled = false

  var body: some View {
    Button {
      app.speaker.say(text)
    } label: {
      Image(systemName: app.speaker.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
        .font(.body.weight(.semibold))
        .foregroundStyle(Theme.ink)
        .frame(width: 44, height: 44)
        .overlay(Circle().strokeBorder(Theme.ink.opacity(0.22)))
        .contentShape(Circle())
    }
    .buttonStyle(PressScaleStyle())
    .disabled(disabled)
    .opacity(disabled ? 0.35 : 1)
    .accessibilityLabel(label)
  }
}
