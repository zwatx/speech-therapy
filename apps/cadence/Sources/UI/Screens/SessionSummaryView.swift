import SwiftUI

/// The end of a practice session: how the ten tries went, word by word.
struct SessionSummaryView: View {
  @Environment(AppModel.self) private var app
  let model: PracticeModel
  let done: () -> Void
  let again: () -> Void

  @State private var appeared = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var tally: PracticeSession.Tally { model.session.tally }

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        hero
        chips
        if !model.session.tries.isEmpty { words }
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.top, 32)
      .padding(.bottom, 24)
      .page()
    }
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 6) {
        Button("Done", action: done)
          .buttonStyle(.primary)
          .accessibilityIdentifier("summary.done")
        Button("Practice again", action: again).buttonStyle(.quiet)
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.vertical, 10)
      .page()
    }
    .sensoryFeedback(.success, trigger: appeared && model.session.triesUsed > 0)
    .onAppear {
      withAnimation(reduceMotion ? nil : .spring(duration: 0.9, bounce: 0.2).delay(0.15)) {
        appeared = true
      }
    }
  }

  private var hero: some View {
    VStack(spacing: 16) {
      ZStack {
        ProgressRing(value: appeared ? clearShare : 0, lineWidth: 16)
        if let sound = model.sound {
          SoundBubble(sound: sound, size: 96, filled: true)
        }
      }
      .frame(width: 170, height: 170)
      Text(title)
        .font(.system(size: 34, weight: .medium, design: .serif))
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)
    }
  }

  private var clearShare: Double {
    let heard = tally.clear + tally.tryAgain + tally.unsure
    return heard == 0 ? 0 : Double(tally.clear) / Double(heard)
  }

  private var chips: some View {
    HStack(spacing: 10) {
      if tally.clear > 0 { chip("\(tally.clear)", "clear", Theme.clear) }
      if tally.tryAgain > 0 { chip("\(tally.tryAgain)", "try again", Theme.again) }
      if tally.unsure > 0 { chip("\(tally.unsure)", "not yet", Theme.accent) }
      if tally.withoutFeedback > 0 { chip("\(tally.withoutFeedback)", "no feedback", Theme.muted) }
    }
  }

  private func chip(_ value: String, _ label: String, _ color: Color) -> some View {
    VStack(spacing: 2) {
      Text(value).font(.system(size: 26, weight: .medium, design: .serif)).foregroundStyle(color)
      Text(label).font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 12)
    .accessibilityElement(children: .combine)
  }

  private var words: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.session.tries.enumerated()), id: \.offset) { index, attempt in
        HStack(spacing: 12) {
          Image(systemName: symbol(attempt.outcome))
            .font(.title3)
            .foregroundStyle(color(attempt.outcome))
            .frame(width: 28)
            .accessibilityHidden(true)
          PracticeWordText(word: attempt.word, highlight: color(attempt.outcome), size: 24)
            .accessibilityRemoveTraits(.isHeader)
          Spacer(minLength: 12)
          Text(label(attempt))
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        if index < model.session.tries.count - 1 { Hairline().padding(.leading, 40) }
      }
    }
    .padding(.vertical, 8)
    .ruled()
  }

  private var title: String {
    let name = app.profile?.displayName
    if model.session.triesUsed == 0 { return "No tries this time" }
    // Praise for effort unless something was heard clearly (or, with a model that returns
    // them, there were error verdicts to go on).
    if tally.clear + tally.tryAgain == 0 {
      return name.map { "Thanks for practicing, \($0)!" } ?? "Thanks for practicing!"
    }
    if tally.clear >= 7 { return name.map { "Great job, \($0)!" } ?? "Great job!" }
    return name.map { "Nice work, \($0)!" } ?? "Nice work!"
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

  private func symbol(_ outcome: TryOutcome) -> String {
    switch outcome {
    case .clear: "checkmark.circle.fill"
    case .tryAgain: "arrow.counterclockwise.circle.fill"
    case .unsure: "circle.dashed"
    default: "minus.circle"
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
