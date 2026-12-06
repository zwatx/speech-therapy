import SwiftUI

/// The end of a practice session: the clear words, big, then every word.
struct SessionSummaryView: View {
  @Environment(AppModel.self) private var app
  let model: PracticeModel
  let done: () -> Void
  let again: () -> Void

  @State private var appeared = false
  @State private var burst = 0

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
        Button("Practice again", action: again)
          .buttonStyle(.primary)
          .accessibilityIdentifier("summary.again")
        Button("Done", action: done)
          .buttonStyle(.quiet)
          .accessibilityIdentifier("summary.done")
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.vertical, 10)
      .page()
    }
    .sensoryFeedback(.success, trigger: appeared && model.session.triesUsed > 0)
    .onAppear {
      appeared = true
      // ClearBurst skips itself with Reduce Motion.
      if tally.clear > 0 { burst += 1 }
    }
  }

  /// The number of clear words, big, with a burst; before any clear word, the sound itself.
  private var hero: some View {
    VStack(spacing: 16) {
      ZStack {
        if tally.clear > 0 {
          VStack(spacing: 0) {
            Text("\(tally.clear)")
              .font(.system(size: 96, weight: .medium, design: .serif))
              .foregroundStyle(Theme.clear)
              .contentTransition(.numericText())
            Text(tally.clear == 1 ? "clear word" : "clear words")
              .font(.headline)
              .foregroundStyle(Theme.muted)
          }
          .accessibilityElement(children: .combine)
          ClearBurst(trigger: burst)
        } else if let sound = model.sound {
          SoundBubble(sound: sound, size: 96, filled: true)
        }
      }
      .frame(minHeight: 140)
      Text(title)
        .font(.system(size: 34, weight: .medium, design: .serif))
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)
    }
  }

  /// Neutral counts only: how many words, and any tries the service couldn't answer.
  private var chips: some View {
    HStack(spacing: 10) {
      if model.session.triesUsed > 0 {
        chip("\(model.session.triesUsed)", model.session.triesUsed == 1 ? "word" : "words", Theme.ink)
      }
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

  /// Every word: clear ones marked in green, the rest listed quietly, never as misses.
  private var words: some View {
    VStack(spacing: 0) {
      ForEach(Array(model.session.tries.enumerated()), id: \.offset) { index, attempt in
        let clear = attempt.outcome.isClear
        HStack(spacing: 12) {
          Image(systemName: "checkmark.circle.fill")
            .font(.title3)
            .foregroundStyle(Theme.clear)
            .frame(width: 28)
            .opacity(clear ? 1 : 0)
            .accessibilityHidden(true)
          PracticeWordText(
            word: attempt.word, highlight: clear ? Theme.clear : Theme.muted,
            color: clear ? Theme.ink : Theme.muted, size: 24
          )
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
    if tally.clear >= 5 { return name.map { "Great job, \($0)!" } ?? "Great job!" }
    return name.map { "Nice work, \($0)!" } ?? "Nice work!"
  }

  /// Only clear tries and tries without feedback get a word; nothing names what was heard.
  private func label(_ attempt: PracticeSession.Try) -> String {
    switch attempt.outcome {
    case .clear: "Clear"
    case .noFeedback: "No feedback"
    case .unsure, .tryAgain, .notCaught, .differentWord: ""
    }
  }
}
