import SwiftUI

/// Home: one obvious next thing to do, the child's sounds with their progress, and the
/// sound check.
struct HomeView: View {
  @Environment(AppModel.self) private var app
  @State private var showingPicker = false
  @State private var showingSettings = false
  @ScaledMetric(relativeTo: .largeTitle) private var markSize: CGFloat = 88

  private var data: AppData { app.store.data }
  private var nextSoundID: String? {
    NextPractice.sound(focus: data.focusSounds, attempts: data.attempts)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        greeting
        nextUp.padding(.top, 36)
        if !data.focusSounds.isEmpty { yourSounds.padding(.top, 48) }
        soundCheck.padding(.top, 44)
        ParentNote(alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, 48)
      }
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 32)
      .page()
    }
    .background(Theme.paper.ignoresSafeArea())
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          showingSettings = true
        } label: {
          Image(systemName: "gearshape")
        }
        .accessibilityLabel("Settings")
      }
    }
    .toolbarBackground(Theme.paper, for: .navigationBar)
    .navigationDestination(for: String.self) { soundID in SoundDetailView(soundID: soundID) }
    .onChange(of: app.pickerRequested, initial: true) { _, requested in
      if requested {
        showingPicker = true
        app.pickerRequested = false
      }
    }
    .sheet(isPresented: $showingPicker) {
      SoundPickerView(exclude: Set(data.focusSounds)) { id in
        app.store.addFocus(id)
      }
    }
    .sheet(
      isPresented: $showingSettings,
      onDismiss: {
        if let next = app.pendingCover {
          app.pendingCover = nil
          app.cover = next
        }
      }
    ) { SettingsView() }
  }

  // MARK: Sections

  private var greeting: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(app.profile?.displayName.map { "Hi, \($0)" } ?? "Hi there")
        .font(.system(.largeTitle, design: .serif).weight(.medium))
        .accessibilityAddTraits(.isHeader)
      Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day())
        .font(.subheadline)
        .foregroundStyle(Theme.muted)
    }
    .padding(.top, 8)
  }

  @ViewBuilder
  private var nextUp: some View {
    if let id = nextSoundID, let sound = Sounds.sound(id: id) {
      let progress = SoundProgress(soundID: id, attempts: data.attempts)
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .lastTextBaseline, spacing: 16) {
          Text(sound.letters)
            .font(.system(size: markSize, weight: .regular, design: .serif))
            .foregroundStyle(Theme.accent)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("Practice the \(sound.name) sound")
              .font(.serif(.title2, weight: .medium))
            Text(nextUpDetail(progress))
              .font(.subheadline)
              .foregroundStyle(Theme.muted)
          }
          .padding(.bottom, 14)
        }
        Button("Start practice") { app.cover = .practice(soundID: id) }
          .buttonStyle(.primary)
          .padding(.top, 16)
          .accessibilityIdentifier("home.practice")
        serviceNote.padding(.top, 10)
      }
    } else {
      VStack(alignment: .leading, spacing: 12) {
        Text("Pick a sound to practice")
          .font(.serif(.title2, weight: .medium))
        Text(
          data.checks.isEmpty
            ? "Take the sound check and Cadence will suggest sounds, or choose one yourself."
            : "Choose a sound to practice. Short sessions of ten tries work best."
        )
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
        Button("Choose a sound") { showingPicker = true }
          .buttonStyle(.primary)
          .padding(.top, 8)
        serviceNote
      }
    }
  }

  @ViewBuilder
  private var serviceNote: some View {
    if app.serviceStatus == .unavailable {
      Label("Feedback is off right now. You can still record and listen back.", systemImage: "wifi.slash")
        .font(.footnote)
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func nextUpDetail(_ progress: SoundProgress) -> String {
    guard let last = progress.sessions.first?.date else { return "10 tries, about 3 minutes" }
    return "10 tries · last time \(last.formatted(.relative(presentation: .named)))"
  }

  private var yourSounds: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Your sounds")
        .font(.serif(.title3, weight: .medium))
        .accessibilityAddTraits(.isHeader)
        .padding(.bottom, 6)
      ForEach(data.focusSounds, id: \.self) { id in
        if let sound = Sounds.sound(id: id) {
          NavigationLink(value: id) {
            SoundRow(sound: sound, progress: SoundProgress(soundID: id, attempts: data.attempts))
          }
          .buttonStyle(.plain)
          Hairline()
        }
      }
      Button {
        showingPicker = true
      } label: {
        Label("Add a sound", systemImage: "plus")
      }
      .buttonStyle(.quiet)
      .padding(.top, 6)
    }
  }

  private var soundCheck: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Sound check")
        .font(.serif(.title3, weight: .medium))
        .accessibilityAddTraits(.isHeader)
      if let latest = data.latestCheck {
        Text(CheckCopy.homeSummary(latest))
          .foregroundStyle(Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
        Button("Check again") { app.cover = .soundCheck }
          .buttonStyle(.quiet)
          .accessibilityIdentifier("home.recheck")
      } else {
        Text("Twelve words, about two minutes. Cadence listens and suggests sounds to practice.")
          .foregroundStyle(Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
        Button("Take the sound check") { app.cover = .soundCheck }
          .buttonStyle(.quiet)
      }
    }
  }
}

/// A sound in the home list: its letters, name, recent tries and a plain summary.
struct SoundRow: View {
  let sound: Sound
  let progress: SoundProgress

  var body: some View {
    HStack(spacing: 16) {
      SoundMark(sound: sound, style: .largeTitle)
        .frame(minWidth: 44)
      VStack(alignment: .leading, spacing: 4) {
        Text(sound.title).font(.headline)
        // The marks and the number describe the same recent tries.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) { marks; summary }
          VStack(alignment: .leading, spacing: 4) { marks; summary }
        }
      }
      Spacer(minLength: 8)
      Image(systemName: "chevron.right")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Theme.faint)
        .accessibilityHidden(true)
    }
    .padding(.vertical, 14)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private var marks: some View {
    if !progress.recent.isEmpty { VerdictStrip(verdicts: progress.recent) }
  }

  private var summary: some View {
    Text(progress.summary)
      .font(.subheadline)
      .foregroundStyle(Theme.muted)
      .fixedSize(horizontal: false, vertical: true)
  }
}
