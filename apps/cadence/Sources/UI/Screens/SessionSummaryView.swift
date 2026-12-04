import SwiftUI

/// The end of a practice session: how the ten tries went, word by word.
struct SessionSummaryView: View {
  @Environment(AppModel.self) private var app
  let model: PracticeModel
  let done: () -> Void
  let again: () -> Void

  @State private var appeared = false

  private var tally: PracticeSession.Tally { model.session.tally }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text(title)
          .font(.system(.largeTitle, design: .serif).weight(.medium))
          .accessibilityAddTraits(.isHeader)
          .padding(.top, 56)
        Text("\(model.session.triesUsed) tries on \(model.sound?.spokenName ?? "this sound")")
          .font(.title3)
          .foregroundStyle(Theme.muted)
          .padding(.top, 6)

        TryDots(outcomes: model.session.tries.map(\.outcome), goal: model.session.goal, size: 13)
          .padding(.top, 28)

        tallyText
          .font(.body)
          .padding(.top, 20)
          .fixedSize(horizontal: false, vertical: true)

        VStack(spacing: 0) {
          ForEach(Array(model.session.tries.enumerated()), id: \.offset) { _, attempt in
            HStack(alignment: .firstTextBaseline) {
              PracticeWordText(word: attempt.word, highlight: color(attempt.outcome), size: 22)
                .accessibilityRemoveTraits(.isHeader)
              Spacer(minLength: 12)
              Text(label(attempt))
                .font(.subheadline)
                .foregroundStyle(color(attempt.outcome))
                .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 10)
            Hairline()
          }
        }
        .padding(.top, 28)
      }
      .foregroundStyle(Theme.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 24)
      .page()
    }
    .background(Theme.paper.ignoresSafeArea())
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 4) {
        Button("Done", action: done)
          .buttonStyle(.primary)
          .accessibilityIdentifier("summary.done")
        Button("Practice again", action: again).buttonStyle(.quiet)
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.vertical, 12)
      .page()
      .background(Theme.paper.opacity(0.96).ignoresSafeArea())
    }
    .sensoryFeedback(.success, trigger: appeared && model.session.triesUsed > 0)
    .onAppear { appeared = true }
  }

  private var title: String {
    let name = app.profile?.displayName
    if model.session.triesUsed == 0 { return "No tries this time" }
    // Praise for effort unless something was heard clearly (or, with a model that returns
    // them, there were error verdicts to go on).
    if tally.clear + tally.tryAgain == 0 {
      return name.map { "Thanks for practicing, \($0)." } ?? "Thanks for practicing."
    }
    if tally.clear >= 7 { return name.map { "Great job, \($0)." } ?? "Great job." }
    return name.map { "Nice work, \($0)." } ?? "Nice work."
  }

  private var tallyText: Text {
    var parts: [Text] = []
    if tally.clear > 0 { parts.append(Text("\(tally.clear) clear").foregroundStyle(Theme.clear)) }
    if tally.tryAgain > 0 {
      parts.append(Text("\(tally.tryAgain) to keep practicing").foregroundStyle(Theme.again))
    }
    if tally.unsure > 0 {
      parts.append(Text("\(tally.unsure) not clear yet").foregroundStyle(Theme.muted))
    }
    if tally.withoutFeedback > 0 {
      parts.append(Text("\(tally.withoutFeedback) without feedback").foregroundStyle(Theme.muted))
    }
    guard var text = parts.first else { return Text("No tries this time.") }
    for part in parts.dropFirst() { text = Text("\(text) · \(part)") }
    return text
  }

  private func label(_ attempt: PracticeSession.Try) -> String {
    switch attempt.outcome {
    case .clear: return "Clear"
    case .unsure: return "Not clear yet"
    case .noFeedback: return "No feedback"
    case .tryAgain(let f):
      if let heard = Spelling.namedRespelling(
        of: attempt.word, verdict: f.verdict, heardPhone: f.heardPhone, pattern: f.pattern)
      {
        return "Sounded like “\(heard)”"
      }
      return "Try again"
    case .notCaught, .differentWord: return ""
    }
  }

  private func color(_ outcome: TryOutcome) -> Color {
    switch outcome {
    case .clear: Theme.clear
    case .tryAgain: Theme.again
    default: Theme.muted
    }
  }
}
