import SwiftUI

/// The practice word, huge, with the letters for the target sound in color.
struct PracticeWordText: View {
  let word: PracticeWord
  let highlight: Color
  /// The color of the other letters.
  let color: Color
  @ScaledMetric private var size: CGFloat

  init(
    word: PracticeWord, highlight: Color = Theme.accent, color: Color = Theme.ink, size: CGFloat = 72
  ) {
    self.word = word
    self.highlight = highlight
    self.color = color
    _size = ScaledMetric(wrappedValue: size, relativeTo: size > 30 ? .largeTitle : .title3)
  }

  var body: some View {
    Text(attributed)
      .font(.system(size: size, weight: .medium, design: .serif))
      .foregroundStyle(color)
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

/// The voice stage: a glass panel holding the waveform, with the answer floating on top.
struct VoiceStage<Overlay: View>: View {
  let mode: WaveformView.Mode
  let levels: [Float]
  var height: CGFloat = 84
  @ViewBuilder var overlay: () -> Overlay

  var body: some View {
    WaveformView(mode: mode, levels: levels)
      .frame(height: height)
      .frame(maxWidth: .infinity)
      .overlay(alignment: .bottom) { overlay() }
  }
}

/// The answer to one try, short: an icon, one headline, at most one more line.
struct ResultBanner: View {
  enum Tone { case clear, again, neutral, off }

  let tone: Tone
  let headline: String
  let detail: String?

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: symbol)
        .font(.title2)
        .foregroundStyle(color)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(headline)
          .font(.serif(.title3))
          .foregroundStyle(Theme.ink)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("feedback.headline")
        if let detail {
          Text(detail)
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }

  private var symbol: String {
    switch tone {
    case .clear: "checkmark.circle.fill"
    case .again: "arrow.counterclockwise.circle.fill"
    case .neutral: "ear"
    case .off: "wifi.slash"
    }
  }

  private var color: Color {
    switch tone {
    case .clear: Theme.clear
    case .again: Theme.again
    case .neutral: Theme.muted
    case .off: Theme.muted
    }
  }
}

/// Segmented progress through a session: one segment per try. Practice colors each try by
/// its outcome; the sound check only fills the words done, in ink.
struct TryProgress: View {
  private let fills: [Color]
  private let label: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(outcomes: [TryOutcome], goal: Int) {
    fills = (0..<goal).map { Self.color(outcomes.indices.contains($0) ? outcomes[$0] : nil) }
    label = Self.accessibilityText(outcomes: outcomes, goal: goal)
  }

  init(done: Int, goal: Int, label: String) {
    fills = (0..<goal).map { $0 < done ? Theme.ink : Theme.hairline }
    self.label = label
  }

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(fills.enumerated()), id: \.offset) { _, fill in
        Capsule()
          .fill(fill)
          .frame(width: 14, height: 6)
      }
    }
    .frame(height: 44)
    .animation(reduceMotion ? nil : .spring(duration: 0.3), value: fills)
    .accessibilityElement()
    .accessibilityLabel(label)
  }

  private static func color(_ outcome: TryOutcome?) -> Color {
    switch outcome {
    case .clear?: Theme.clear
    case .tryAgain?: Theme.again
    case .unsure?: Theme.muted
    case .noFeedback?: Theme.muted
    default: Theme.hairline
    }
  }

  private static func accessibilityText(outcomes: [TryOutcome], goal: Int) -> String {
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
}

/// Plays the example word. The one "hear" control on practice screens.
struct HearButton: View {
  @Environment(AppModel.self) private var app
  let word: String
  var disabled = false
  var before: () -> Void = {}

  var body: some View {
    Button {
      before()
      app.speaker.say(word)
    } label: {
      Label("Hear it", systemImage: "speaker.wave.2.fill")
        .symbolEffect(.variableColor.iterative, isActive: app.speaker.isSpeaking)
    }
    .buttonStyle(PillButtonStyle(active: app.speaker.isSpeaking))
    // The example voice must never be recorded as the child's try.
    .disabled(disabled)
    .accessibilityIdentifier("hear")
  }
}

extension TryController {
  /// The microphone's look for the current phase.
  var micMode: HoldToTalkButton.Mode {
    switch phase {
    case .recording: .recording
    case .listening: .listening
    default: .ready
    }
  }
}
