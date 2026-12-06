import Charts
import SwiftUI

/// One sound: the moving mouth, progress from stored tries, and recent tries.
struct SoundDetailView: View {
  @Environment(AppModel.self) private var app
  let soundID: String

  private var sound: Sound? { Sounds.sound(id: soundID) }
  private var attempts: [Attempt] {
    app.store.data.attempts.filter { $0.soundID == soundID }.sorted { $0.date > $1.date }
  }
  private var progress: SoundProgress {
    SoundProgress(soundID: soundID, attempts: app.store.data.attempts)
  }
  private var isFocus: Bool { app.store.data.focusSounds.contains(soundID) }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        hero
        howCard
        progressCard
        if !attempts.isEmpty { recentCard }
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 24)
      .page()
    }
    .background(AmbientBackground(intensity: 0.6))
    .scrollEdgeEffectStyle(.soft, for: .top)
    .navigationTitle(sound.map { "\($0.name) sound" } ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          if isFocus { app.store.removeFocus(soundID) } else { app.store.addFocus(soundID) }
        } label: {
          Image(systemName: isFocus ? "pin.fill" : "pin")
        }
        .accessibilityLabel(isFocus ? "Remove from your sounds" : "Add to your sounds")
        .sensoryFeedback(.selection, trigger: isFocus)
      }
    }
    .safeAreaInset(edge: .bottom) {
      Button {
        app.cover = .practice(soundID: soundID)
      } label: {
        Text("Practice \(sound?.name ?? "")")
      }
      .buttonStyle(.primary)
      .padding(.horizontal, Theme.gutter)
      .padding(.vertical, 10)
      .page()
      .accessibilityIdentifier("detail.practice")
    }
  }

  @ViewBuilder
  private var hero: some View {
    if let sound {
      // One line: "R, as in rabbit", with the sound's letters in the accent color.
      Text("\(Text("\(sound.name),").foregroundStyle(Theme.accent)) as in \(sound.example)")
        .font(.serif(.largeTitle))
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .accessibilityLabel("\(sound.name), as in \(sound.example)")
    }
  }

  private var howCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      MouthPlayerView(soundID: soundID, diagramHeight: 190)
      // The same sound from the front: what the lips look like, as in the mirror.
      HStack(spacing: 16) {
        LipsView(live: LipShape.target(for: soundID))
          .frame(width: 110, height: 64)
          .accessibilityHidden(true)
        Text(MouthTargets.target(for: soundID)?.look ?? "Lips relaxed")
          .font(.serif(.headline))
      }
      .accessibilityElement(children: .combine)
      Text(SoundGuides.guide(for: soundID).howTo)
        .font(.body)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 18)
    .ruled()
  }

  @ViewBuilder
  private var progressCard: some View {
    let p = progress
    VStack(alignment: .leading, spacing: 14) {
      SectionTitle("Progress")
      if p.totalTries == 0 {
        Label("Practice to see progress here.", systemImage: "chart.bar")
          .foregroundStyle(Theme.muted)
      } else if p.clear == 0, p.heard > 0 {
        // Nothing clear yet: no ring (an empty track reads as zero), just the tries so far.
        VStack(alignment: .leading, spacing: 10) {
          Text(p.totalTries == 1 ? "1 try so far" : "\(p.totalTries) tries so far")
            .font(.serif(.title2))
          VerdictDots(verdicts: p.recent)
          Text("Clear tries will light up here.")
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
      } else if let rate = p.clearRate {
        HStack(spacing: 18) {
          ZStack {
            ProgressRing(value: rate, lineWidth: 10)
            // A percentage only means something after a few tries; before that, the count.
            Text(p.heard >= 5 ? rate.formatted(.percent.precision(.fractionLength(0))) : "\(p.clear)")
              .font(.serif(.headline))
          }
          .frame(width: 84, height: 84)
          VStack(alignment: .leading, spacing: 4) {
            Text("\(p.clear) of \(p.heard) clear")
              .font(.serif(.title2))
            Text(p.withoutFeedback > 0 ? "+ \(p.withoutFeedback) without feedback" : "All time")
              .font(.subheadline)
              .foregroundStyle(Theme.muted)
          }
          .accessibilityElement(children: .combine)
        }
        let heardSessions = Array(p.sessions.filter { $0.heard > 0 }.prefix(10))
        if heardSessions.count > 1 {
          SessionChart(sessions: Array(heardSessions.reversed()))
            .frame(height: 140)
        }
      } else {
        Label(
          p.withoutFeedback == 1 ? "1 try without feedback" : "\(p.withoutFeedback) tries without feedback",
          systemImage: "wifi.slash"
        )
        .foregroundStyle(Theme.muted)
      }
    }
    .padding(.vertical, 18)
    .ruled()
  }

  private var recentCard: some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionTitle("Recent tries").padding(.bottom, 6)
      ForEach(attempts.prefix(8)) { attempt in
        AttemptRow(attempt: attempt)
        if attempt.id != attempts.prefix(8).last?.id { Hairline() }
      }
    }
    .padding(.vertical, 18)
    .ruled()
  }
}

/// Clear tries per session as bars over the tries the service heard.
struct SessionChart: View {
  let sessions: [SoundProgress.Session]

  var body: some View {
    Chart {
      ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
        // Stacked: clear on the bottom, the rest of the heard tries above it.
        BarMark(x: .value("Session", index + 1), y: .value("Tries", session.clear))
          .foregroundStyle(Theme.clear)
        BarMark(x: .value("Session", index + 1), y: .value("Tries", session.heard - session.clear))
          .foregroundStyle(Theme.hairline)
      }
    }
    .chartXAxis(.hidden)
    .chartYAxis {
      AxisMarks(position: .leading, values: .automatic(desiredCount: 3))
    }
    .accessibilityLabel("Clear tries in the last \(sessions.count) sessions with feedback")
  }
}

/// One recent try. Only clear tries are marked; the rest are listed quietly, never as
/// misses, and no try names what was heard.
struct AttemptRow: View {
  let attempt: Attempt

  private var isClear: Bool { attempt.verdict == .correct }

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "checkmark.circle.fill")
        .font(.title3)
        .foregroundStyle(Theme.clear)
        .frame(width: 28)
        .opacity(isClear ? 1 : 0)
        .accessibilityHidden(true)
      Text(attempt.word)
        .font(.serif(.title3))
        .foregroundStyle(isClear ? Theme.ink : Theme.muted)
      Spacer(minLength: 8)
      Text(description)
        .font(.subheadline)
        .foregroundStyle(Theme.muted)
        .multilineTextAlignment(.trailing)
    }
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
  }

  private var description: String {
    switch attempt.verdict {
    case .correct?: "Clear"
    case nil: "No feedback"
    default: ""
    }
  }
}
