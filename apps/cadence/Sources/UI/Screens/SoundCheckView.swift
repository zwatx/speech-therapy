import AVFoundation
import SwiftUI

/// The sound check, presented full screen: a short intro, twelve words, then results.
/// From first-run setup the intro is skipped: setup's last page already explains the check.
struct SoundCheckView: View {
  @Environment(AppModel.self) private var app
  var skipIntro = false
  @State private var model: SoundCheckModel?

  var body: some View {
    ZStack {
      AmbientBackground(tint: Theme.accent)
      if let model { SoundCheckContent(model: model, skipIntro: skipIntro, close: close) }
    }
    .onAppear {
      guard model == nil else { return }
      let model = SoundCheckModel(app: app)
      self.model = model
      if skipIntro { Task { await model.begin() } }
    }
  }

  private func close() {
    model?.close()
    app.cover = nil
  }
}

private struct SoundCheckContent: View {
  @Environment(AppModel.self) private var app
  let model: SoundCheckModel
  let skipIntro: Bool
  let close: () -> Void
  @State private var choosingSound = false
  @State private var pickedSound: String?
  @State private var confirmingClose = false

  var body: some View {
    Group {
      switch model.stage {
      case .intro:
        if skipIntro {
          // Starting straight away: only the close button while the service is checked.
          VStack(spacing: 0) {
            TopBar(close: close) { EmptyView() }
            Spacer()
          }
          .page()
        } else {
          CheckIntro(
            name: model.name, firstTime: model.isFirstCheck,
            begin: { Task { await model.begin() } }, close: close)
        }
      case .word, .again:
        CheckWordStep(model: model, close: requestClose)
      case .serviceDown:
        ServiceDownView(
          retry: { Task { await model.retryService() } },
          chooseSound: { choosingSound = true }, close: close
        )
        .sheet(
          isPresented: $choosingSound,
          onDismiss: {
            // Change the full-screen cover only after the sheet has gone.
            guard let id = pickedSound else { return }
            model.close()
            app.store.addFocus(id)
            app.cover = .practice(soundID: id)
          }
        ) {
          SoundPickerView(exclude: []) { pickedSound = $0 }
        }
      case .handback:
        HandbackView(name: model.name, next: model.showResults)
      case .results:
        if let record = model.savedRecord {
          CheckResultsView(record: record, previous: model.previous) { chosen in
            model.choose(chosen)
            model.close()
            if let first = chosen.first {
              app.cover = .practice(soundID: first)
            } else {
              app.cover = nil
            }
          } done: {
            close()
          }
        }
      }
    }
    .confirmationDialog(
      "Stop the sound check?", isPresented: $confirmingClose, titleVisibility: .visible
    ) {
      Button("Stop and lose these words", role: .destructive, action: close)
      Button("Keep going", role: .cancel) {}
    } message: {
      Text("Nothing is saved until all twelve words are done.")
    }
  }

  private func requestClose() {
    if model.hasProgress { confirmingClose = true } else { close() }
  }
}

/// Before the results: the child hands the phone back to the grown-up.
private struct HandbackView: View {
  let name: String?
  let next: () -> Void
  @State private var appeared = false
  @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40

  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      VStack(spacing: 24) {
        HeroSymbol(systemName: "hands.clap.fill", color: Theme.clear, size: 140)
        Text(name.map { "All done, \($0)!" } ?? "All done!")
          .font(.system(size: titleSize, weight: .medium, design: .serif))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        Label("Hand the phone to a grown-up", systemImage: "arrow.left.arrow.right")
          .font(.headline)
          .foregroundStyle(Theme.muted)
      }
      .padding(.horizontal, Theme.gutter)
      Spacer()
      Button("See results", action: next)
        .buttonStyle(.primary)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 12)
        .accessibilityIdentifier("check.results")
    }
    .page()
    .sensoryFeedback(.success, trigger: appeared)
    .onAppear { appeared = true }
  }
}

private struct CheckIntro: View {
  let name: String?
  let firstTime: Bool
  let begin: () -> Void
  let close: () -> Void
  @AppStorage(Preferences.holdToTalkKey) private var holdToTalk = true
  @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 40

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) { EmptyView() }
      Spacer()
      VStack(spacing: 28) {
        HeroSymbol(systemName: "waveform.badge.magnifyingglass", color: Theme.accent, size: 120)
        VStack(spacing: 8) {
          Text(firstTime ? "Sound check" : "Check again")
            .font(.system(size: titleSize, weight: .medium, design: .serif))
            .accessibilityAddTraits(.isHeader)
          Text("Hand the phone to \(name ?? "your child")")
            .font(.title3.weight(.medium))
            .foregroundStyle(Theme.muted)
        }
        .multilineTextAlignment(.center)
        TalkSteps(holdToTalk: holdToTalk)
      }
      .padding(.horizontal, Theme.gutter)
      Spacer()
      Button("Begin", action: begin)
        .buttonStyle(.primary)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 12)
        .accessibilityIdentifier("check.begin")
    }
    .page()
  }
}

/// How to record a word, as three pictures: hold, say it, let go (or tap, say it, tap again).
struct TalkSteps: View {
  let holdToTalk: Bool

  var body: some View {
    HStack(spacing: 12) {
      step(holdToTalk ? "hand.tap.fill" : "hand.point.up.left.fill", holdToTalk ? "Hold" : "Tap")
      step("text.bubble.fill", "Say it")
      step(holdToTalk ? "hand.raised.fill" : "stop.fill", holdToTalk ? "Let go" : "Tap again")
    }
  }

  private func step(_ symbol: String, _ text: String) -> some View {
    VStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.title2.weight(.semibold))
        .foregroundStyle(Theme.accent)
        .frame(width: 60, height: 60)
        .background(Circle().fill(Theme.accentWash))
      Text(text)
        .font(.subheadline.weight(.semibold))
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .combine)
  }
}

private struct CheckWordStep: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(Preferences.holdToTalkKey) private var holdToTalk = true
  let model: SoundCheckModel
  let close: () -> Void
  /// Identifies the press that may own the next recording; cleared on release.
  @State private var pressID: UUID?
  @State private var hint: String?
  @State private var gatingSettings = false

  private var tryController: TryController { model.tryController }

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) {
        // The same dashes as practice; the word number is for VoiceOver only.
        TryProgress(
          done: model.check.index, goal: model.check.words.count,
          label: "Word \(min(model.check.index + 1, model.check.words.count)) of \(model.check.words.count)")
          .accessibilityIdentifier("check.progress")
      } trailing: {
        Button(action: model.skip) { Image(systemName: "forward.fill") }
          .buttonStyle(.glassIcon)
          .disabled(tryController.isBusy)
          .accessibilityLabel("Skip this word")
          .accessibilityIdentifier("skip")
      }
      FitOrScroll {
        Spacer(minLength: 16)

        if let word = model.word {
          VStack(spacing: 18) {
            PracticeWordText(word: word, highlight: Theme.ink, size: 80)
              .padding(.horizontal, Theme.gutter)
              .id(word.text)
              .transition(.wordChange(reduceMotion: reduceMotion))
            HearButton(word: word.text, disabled: tryController.isBusy)
          }
          .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1), value: word.text)
        }

        Spacer(minLength: 16)

        VStack(spacing: 12) {
          VoiceStage(mode: waveMode, levels: tryController.levels) { EmptyView() }
          if case .again(let copy) = model.stage {
            ResultBanner(tone: .neutral, headline: copy.headline, detail: copy.detail)
              .transition(.opacity)
              .accessibilityIdentifier("check.again")
          }
        }
        .padding(.horizontal, Theme.gutter)
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: model.stage)

        Spacer(minLength: 16)
      }

      VStack(spacing: 2) {
        HoldToTalkButton(
          mode: tryController.micMode, level: tryController.level, holdToTalk: holdToTalk,
          start: pressStart, stop: pressEnd, cancel: pressCancel)
        RecordHint(
          mode: tryController.micMode, holdToTalk: holdToTalk,
          override: tryController.recordError ? "The microphone didn’t start. Try again." : hint,
          cancel: model.cancelListening)
      }
      .padding(.bottom, 8)
    }
    .page()
    .sensoryFeedback(.success, trigger: model.acceptedCount)
    .onChange(of: tryController.reachedTimeLimit) { _, reached in
      if reached { Task { await model.stopRecording() } }
    }
    .onChange(of: model.stage) { _, stage in
      if case .again(let copy) = stage { Announce.say(copy.spoken) }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { tryController.warmUp() }
      if phase == .background { tryController.coolDown() }
      if phase == .background || (phase == .inactive && tryController.phase == .recording) {
        model.interrupt()
      }
      // An answer lost to leaving the app is dropped; the word is asked again.
      if phase == .background { model.cancelListening() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      _ in model.interrupt()
    }
    .onAppear { tryController.warmUp() }
    .onDisappear { tryController.coolDown() }
    .alert(
      "Cadence needs the microphone",
      isPresented: Binding(get: { tryController.micDenied }, set: { tryController.micDenied = $0 })
    ) {
      Button("Open Settings") { gatingSettings = true }
      Button("Not now", role: .cancel) { close() }
    } message: {
      Text("Turn on Microphone for Cadence in Settings so it can listen to each word.")
    }
    .grownUpGate(
      isPresented: $gatingSettings, message: "Turning on the microphone happens in Settings.",
      perform: SystemSettings.open)
  }

  private var waveMode: WaveformView.Mode {
    switch tryController.phase {
    case .recording: .live
    case .listening: .analyzing
    default: .idle
    }
  }

  private func pressStart() {
    let id = UUID()
    pressID = id
    hint = nil
    Task {
      await model.startRecording()
      // The finger lifted (or another press began) while the microphone was starting or iOS
      // asked for permission: this recording belongs to no one, so discard it.
      if holdToTalk, pressID != id, tryController.phase == .recording {
        model.interrupt()
        hint = "Keep holding while you talk"
      }
    }
  }

  private func pressEnd(_ heldFor: TimeInterval?) {
    pressID = nil
    // Lifted while iOS was still asking for the microphone: never start that recording.
    if tryController.awaitingPermission {
      model.interrupt()
      return
    }
    guard tryController.phase == .recording else { return }
    if let heldFor, heldFor < 0.35 {
      model.interrupt()
      hint = "Keep holding while you talk"
      return
    }
    Task { await model.stopRecording() }
  }

  private func pressCancel() {
    pressID = nil
    model.interrupt()
  }
}

/// Shown when the feedback service can't be reached before a sound check.
struct ServiceDownView: View {
  let retry: () -> Void
  let chooseSound: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) { EmptyView() }
      Spacer()
      VStack(spacing: 20) {
        HeroSymbol(systemName: "wifi.exclamationmark", color: Theme.again, size: 120)
        Text("Cadence can’t listen right now")
          .font(.serif(.title))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        Text("You can still practice: record, play it back, and compare.")
          .font(.body)
          .foregroundStyle(Theme.muted)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, Theme.gutter)
      Spacer()
      VStack(spacing: 6) {
        Button("Try again", action: retry).buttonStyle(.primary)
        Button("Practice without feedback", action: chooseSound).buttonStyle(.quiet)
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 12)
    }
    .page()
  }
}
