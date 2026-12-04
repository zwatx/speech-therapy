import SwiftUI

/// One sound: how it's made, progress from stored tries, and recent tries.
struct SoundDetailView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  let soundID: String
  @ScaledMetric(relativeTo: .largeTitle) private var markSize: CGFloat = 72

  private var sound: Sound? { Sounds.sound(id: soundID) }
  private var attempts: [Attempt] {
    app.store.data.attempts.filter { $0.soundID == soundID }.sorted { $0.date > $1.date }
  }
  private var progress: SoundProgress {
    SoundProgress(soundID: soundID, attempts: app.store.data.attempts)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if let sound {
          HStack(alignment: .lastTextBaseline, spacing: 16) {
            Text(sound.letters)
              .font(.system(size: markSize, design: .serif))
              .foregroundStyle(Theme.accent)
              .accessibilityHidden(true)
            Text("as in “\(sound.example)”")
              .font(.serif(.title2))
              .foregroundStyle(Theme.muted)
          }
        }

        sectionTitle("How it’s made")
        HowItsMadeView(soundID: soundID)

        sectionTitle("Progress")
        progressSection

        if !attempts.isEmpty {
          sectionTitle("Recent tries")
          VStack(spacing: 0) {
            ForEach(attempts.prefix(12)) { attempt in
              AttemptRow(attempt: attempt)
              Hairline()
            }
          }
        }

        if app.store.data.focusSounds.contains(soundID) {
          Button("Remove from your sounds", role: .destructive) {
            app.store.removeFocus(soundID)
            dismiss()
          }
          .buttonStyle(QuietButtonStyle(color: Theme.muted))
          .padding(.top, 32)
        }
      }
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 24)
      .page()
    }
    .background(Theme.paper.ignoresSafeArea())
    .navigationTitle(sound?.title ?? "")
    .navigationBarTitleDisplayMode(.inline)
    // A solid bar so scrolled content never runs under the back button.
    .toolbarBackground(Theme.paper, for: .navigationBar)
    .toolbarBackgroundVisibility(.visible, for: .navigationBar)
    .safeAreaInset(edge: .bottom) {
      Button("Practice \(sound?.name ?? "")") { app.cover = .practice(soundID: soundID) }
        .buttonStyle(.primary)
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, 12)
        .page()
        .background(Theme.paper.opacity(0.96).ignoresSafeArea())
    }
  }

  private func sectionTitle(_ text: String) -> some View {
    Text(text)
      .font(.serif(.title3, weight: .medium))
      .accessibilityAddTraits(.isHeader)
      .padding(.top, 36)
      .padding(.bottom, 12)
  }

  @ViewBuilder
  private var progressSection: some View {
    let p = progress
    if p.totalTries == 0 {
      Text("No tries yet. Progress shows up here after practice.")
        .foregroundStyle(Theme.muted)
    } else {
      VStack(alignment: .leading, spacing: 14) {
        if p.clear == 0, p.heard > 0 {
          Text("No clear tries yet. Cadence only says clear when it’s sure, so this doesn’t mean wrong.")
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        } else if let rate = p.clearRate {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(p.clear) of \(p.heard)")
              .font(.serif(.title, weight: .medium))
            Text("tries sounded clear, all time")
              .foregroundStyle(Theme.muted)
          }
          .accessibilityElement(children: .combine)
          ClearBar(rate: rate)
        }
        if p.withoutFeedback > 0 {
          Text(notCountedLine(p))
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        if p.sessions.count > 1 {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(p.sessions.prefix(6)) { session in
              HStack {
                Text(session.date, format: .dateTime.month(.abbreviated).day())
                  .foregroundStyle(Theme.muted)
                  .frame(minWidth: 70, alignment: .leading)
                Text(
                  session.clear > 0
                    ? "\(session.clear) of \(session.heard) clear"
                    : session.heard > 0 ? "Not clear yet" : "No feedback")
                Spacer()
              }
              .font(.subheadline)
            }
          }
          .padding(.top, 4)
        }
      }
    }
  }

  private func notCountedLine(_ p: SoundProgress) -> String {
    p.withoutFeedback == 1
      ? "1 try without feedback isn’t counted."
      : "\(p.withoutFeedback) tries without feedback aren’t counted."
  }
}

/// A thin bar showing the share of clear tries.
struct ClearBar: View {
  let rate: Double

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.hairline)
        if rate > 0 {
          Capsule().fill(Theme.clear).frame(width: max(6, proxy.size.width * rate))
        }
      }
    }
    .frame(height: 6)
    .accessibilityHidden(true)
  }
}

struct AttemptRow: View {
  let attempt: Attempt

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(attempt.word)
        .font(.serif(.title3))
      Spacer(minLength: 8)
      Text(description)
        .font(.subheadline)
        .foregroundStyle(color)
        .multilineTextAlignment(.trailing)
    }
    .padding(.vertical, 12)
    .accessibilityElement(children: .combine)
  }

  private var description: String {
    guard let verdict = attempt.verdict else { return "No feedback" }
    switch verdict {
    case .correct: return "Clear"
    case .unsure: return "Not clear yet"
    case .substitution, .distortion, .omission:
      if attempt.verdict == .substitution, attempt.pattern != nil,
        let heard = attempt.heardPhone.flatMap(Sounds.sound(phone:)),
        heard.phone != attempt.targetPhone
      {
        return "Sounded like \(heard.name)"
      }
      return "Try again"
    }
  }

  private var color: Color {
    switch attempt.verdict {
    case .correct?: Theme.clear
    case .substitution?, .distortion?, .omission?: Theme.again
    default: Theme.muted
    }
  }
}
