import SwiftUI

/// The main app: Today, Sounds, Progress and Settings under a Liquid Glass tab bar.
struct MainTabView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    @Bindable var app = app
    TabView(selection: $app.tab) {
      Tab("Today", systemImage: "sun.max.fill", value: AppTab.today) { TodayView() }
      Tab("Sounds", systemImage: "character.bubble.fill", value: AppTab.sounds) { SoundsView() }
      Tab("Progress", systemImage: "chart.bar.fill", value: AppTab.progress) { ProgressTabView() }
      Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) { SettingsView() }
    }
  }
}

/// Today: the one next thing to do, this week at a glance, the family's sounds, and the
/// sound check.
struct TodayView: View {
  @Environment(AppModel.self) private var app

  private var data: AppData { app.store.data }
  private var nextSoundID: String? {
    NextPractice.sound(focus: data.focusSounds, attempts: data.attempts)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          if app.store.saveFailed { SaveFailedNotice() }
          if app.serviceStatus == .unavailable { ServiceOffBanner() }
          upNext
          if !data.attempts.isEmpty { WeekCard(attempts: data.attempts) }
          if !data.focusSounds.isEmpty { yourSounds }
          soundCheck
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 24)
        .page()
      }
      .background(AmbientBackground(intensity: 0.8))
      .scrollEdgeEffectStyle(.soft, for: .top)
      .navigationTitle(app.profile?.displayName.map { "Hi, \($0)" } ?? "Hi there")
      .navigationDestination(for: String.self) { SoundDetailView(soundID: $0) }
    }
  }

  // MARK: Sections

  @ViewBuilder
  private var upNext: some View {
    if let id = nextSoundID, let sound = Sounds.sound(id: id) {
      let progress = SoundProgress(soundID: id, attempts: data.attempts)
      VStack(spacing: 18) {
        HStack(spacing: 18) {
          ZStack {
            // A ring only once something was clear: an empty track reads as zero.
            if progress.recentClear > 0, let rate = progress.recentClearRate {
              ProgressRing(value: rate, lineWidth: 6)
            }
            SoundBubble(sound: sound, size: 84, filled: true)
          }
          .frame(width: 104, height: 104)
          VStack(alignment: .leading, spacing: 6) {
            Text("\(sound.name) sound")
              .font(.serif(.title))
            Label(detail(progress), systemImage: "clock")
              .font(.subheadline)
              .foregroundStyle(Theme.muted)
          }
          Spacer(minLength: 0)
        }
        Button {
          app.cover = .practice(soundID: id)
        } label: {
          Text("Start practice")
        }
        .buttonStyle(.primary)
        .accessibilityIdentifier("home.practice")
      }
      .padding(.vertical, 12)
    } else {
      VStack(spacing: 16) {
        HeroSymbol(systemName: "waveform.badge.magnifyingglass", size: 96)
        Text(data.checks.isEmpty ? "Find sounds to practice" : "Pick a sound to practice")
          .font(.serif(.title2))
          .multilineTextAlignment(.center)
        Button(data.checks.isEmpty ? "Start sound check" : "Choose a sound") {
          if data.checks.isEmpty { app.cover = .soundCheck(skipIntro: false) } else { app.tab = .sounds }
        }
        .buttonStyle(.primary)
        .accessibilityIdentifier("home.start")
      }
      .padding(.vertical, 24)
      .frame(maxWidth: .infinity)
    }
  }

  private func detail(_ progress: SoundProgress) -> String {
    guard let last = progress.sessions.first?.date else { return "10 words · 3 min" }
    return "Last time \(last.formatted(.relative(presentation: .named)))"
  }

  private var yourSounds: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionTitle("Your sounds")
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 12) {
          ForEach(data.focusSounds, id: \.self) { id in
            if let sound = Sounds.sound(id: id) {
              NavigationLink(value: id) {
                SoundTile(
                  sound: sound, progress: SoundProgress(soundID: id, attempts: data.attempts))
              }
              .buttonStyle(.plain)
            }
          }
          Button {
            app.tab = .sounds
          } label: {
            VStack(spacing: 10) {
              Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
              Text("Add").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(Theme.muted)
            .frame(width: 96, height: 140)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Add a sound")
        }
        .padding(.vertical, 2)
      }
      .scrollClipDisabled()
    }
  }

  private var soundCheck: some View {
    Button {
      app.cover = .soundCheck(skipIntro: false)
    } label: {
      HStack(spacing: 16) {
        Image(systemName: "waveform.badge.magnifyingglass")
          .font(.title2.weight(.semibold))
          .foregroundStyle(Theme.accent)
          .frame(width: 52, height: 52)
          .background(Circle().fill(Theme.accentWash))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(data.latestCheck == nil ? "Sound check" : "Check again").font(.headline)
          Text(data.latestCheck.map(CheckCopy.shortSummary) ?? "12 words · 2 min")
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
        }
        Spacer(minLength: 8)
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.bold))
          .foregroundStyle(Theme.faint)
          .accessibilityHidden(true)
      }
      .foregroundStyle(Theme.ink)
      .padding(.vertical, 16)
      .ruled()
      .contentShape(RoundedRectangle(cornerRadius: 26))
    }
    .buttonStyle(PressScaleStyle())
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("home.recheck")
  }
}

/// A sound in a horizontal list or grid: its bubble, name and a short honest summary.
struct SoundTile: View {
  let sound: Sound
  let progress: SoundProgress?

  var body: some View {
    VStack(spacing: 8) {
      ZStack {
        if let progress, progress.recentClear > 0, let rate = progress.recentClearRate {
          ProgressRing(value: rate, lineWidth: 4).frame(width: 68, height: 68)
        }
        SoundBubble(sound: sound, size: 56)
      }
      .frame(width: 68, height: 68)
      Text(sound.example)
        .font(.headline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
      if let progress, progress.totalTries > 0 {
        Text(progress.summary)
          .font(.caption)
          .foregroundStyle(Theme.muted)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
    }
    .foregroundStyle(Theme.ink)
    .padding(.vertical, 8)
    .frame(width: 104, height: 140)
    .contentShape(RoundedRectangle(cornerRadius: 24))
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(sound.title), as in \(sound.example)")
    .accessibilityValue(progress.map(\.summary) ?? "")
    .accessibilityIdentifier("sound.\(sound.id)")
  }
}

/// A section title: plain, sentence case.
struct SectionTitle: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.serif(.title3))
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
  }
}

/// This week, starting on the calendar's first weekday, with a dot for each day that had
/// practice.
struct WeekCard: View {
  let attempts: [Attempt]

  private var days: [Date] {
    let calendar = Calendar.current
    let start = PracticeCalendar.weekStart(of: .now, calendar: calendar)
    return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
  }

  var body: some View {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    let practiced = Set(attempts.map { calendar.startOfDay(for: $0.date) })
    let practicedDays = days.filter { practiced.contains($0) }.count
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("\(practicedDays)")
          .font(.system(size: 34, weight: .medium, design: .serif))
          .contentTransition(.numericText())
        Text(practicedDays == 1 ? "practice day this week" : "practice days this week")
          .font(.headline)
          .foregroundStyle(Theme.muted)
      }
      HStack(spacing: 0) {
        ForEach(days, id: \.self) { day in
          let done = practiced.contains(day)
          let isToday = calendar.isDateInToday(day)
          VStack(spacing: 6) {
            Circle()
              .fill(done ? Theme.accent : day > today ? Color.clear : Theme.wash)
              .overlay {
                if done {
                  Image(systemName: "checkmark")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Theme.onAccent)
                }
              }
              .overlay(
                Circle().strokeBorder(
                  isToday && !done ? Theme.accent : day > today ? Theme.hairline : .clear,
                  lineWidth: isToday ? 2 : 1))
              .frame(width: 30, height: 30)
            Text(day.formatted(.dateTime.weekday(.narrow)))
              .font(.caption.weight(isToday ? .bold : .medium))
              .foregroundStyle(isToday ? Theme.ink : Theme.muted)
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .padding(.vertical, 18)
    .ruled()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      practicedDays == 1 ? "Practiced on 1 day this week" : "Practiced on \(practicedDays) days this week")
  }
}

/// Shown when the feedback service isn't answering.
struct ServiceOffBanner: View {
  var body: some View {
    Label("Feedback is off. You can still record and listen.", systemImage: "wifi.slash")
      .font(.subheadline)
      .foregroundStyle(Theme.muted)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Shown when practice couldn't be saved. Doesn't block anything.
struct SaveFailedNotice: View {
  var body: some View {
    Label("Couldn’t save practice. Your iPhone may be full.", systemImage: "exclamationmark.triangle")
      .font(.subheadline)
      .foregroundStyle(Theme.again)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("saveFailed")
  }
}
