import AVFoundation
import SwiftUI

/// A ten-try practice session, presented full screen.
struct PracticeView: View {
  @Environment(AppModel.self) private var app
  let soundID: String
  @State private var model: PracticeModel?

  var body: some View {
    ZStack {
      AmbientBackground()
      if let model {
        switch model.stage {
        case .word: PracticeWordScreen(model: model, close: close)
        case .finished:
          SessionSummaryView(model: model, done: close) {
            model.close()
            self.model = PracticeModel(app: app, soundID: soundID)
          }
        }
      }
    }
    .onAppear {
      if model == nil {
        app.store.addFocus(soundID)
        model = PracticeModel(app: app, soundID: soundID)
      }
    }
  }

  private func close() {
    model?.close()
    app.faceTracker.stop()
    app.cover = nil
  }
}

private struct PracticeWordScreen: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage(Preferences.holdToTalkKey) private var holdToTalk = true
  let model: PracticeModel
  let close: () -> Void
  @State private var showingHow = false
  @State private var mirrorOn = false
  @State private var askingForCamera = false
  @State private var playback = Playback()
  /// Identifies the press that may own the next recording; cleared on release.
  @State private var pressID: UUID?
  @State private var hint: String?
  @State private var gatingSettings = false

  private var tryController: TryController { model.tryController }
  private var soundID: String { model.session.soundID }

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) {
        TryProgress(outcomes: model.session.tries.map(\.outcome), goal: model.session.goal)
      } trailing: {
        Button {
          playback.stop()
          withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1)) { model.next() }
        } label: {
          Image(systemName: "forward.fill")
        }
        .buttonStyle(.glassIcon)
        .disabled(tryController.isBusy || countedResult)
        .opacity(countedResult ? 0 : 1)
        .accessibilityLabel("Skip")
        .accessibilityIdentifier("skip")
      }

      if app.store.saveFailed {
        SaveFailedNotice().padding(.horizontal, Theme.gutter)
      }

      FitOrScroll {
        visual
          .padding(.horizontal, Theme.gutter)
          .padding(.top, 4)

        Spacer(minLength: 8)
        wordBlock
        Spacer(minLength: 12)
      }

      // Pinned above the microphone so the waveform, the live guide and the answer are
      // always in view while the child is holding the button.
      stage
        .padding(.horizontal, Theme.gutter)
        .padding(.top, 8)
        .frame(minHeight: 150, alignment: .top)

      controls
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 8)
    }
    .page()
    .sheet(isPresented: $showingHow) {
      NavigationStack {
        ScrollView {
          HowItsMadeView(soundID: soundID, word: model.word).padding(Theme.gutter)
        }
        .navigationTitle("How to say \(model.sound?.name ?? "it")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            // Plain glass: ink, not the accent.
            Button("Close", systemImage: "xmark") { showingHow = false }
              .tint(Theme.ink)
          }
        }
      }
      .presentationDetents([.large])
      .presentationBackground(Theme.paper)
    }
    .sensoryFeedback(trigger: model.resultCount) { _, _ in
      switch model.result?.outcome {
      case .clear?: .success
      case .tryAgain?: .impact(weight: .light)
      default: nil
      }
    }
    .onChange(of: tryController.reachedTimeLimit) { _, reached in
      if reached { Task { await model.stopRecording() } }
    }
    .onChange(of: model.result) { _, result in
      guard result != nil, let copy = model.copy else { return }
      if Preferences.speakResults { app.speaker.say(copy.headline) } else { Announce.say(copy.headline) }
    }
    // A call, Siri or leaving the app ends a recording; it never counts as a try.
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { tryController.warmUp() }
      if phase == .background { playback.stop(); tryController.coolDown() }
      if phase == .background || (phase == .inactive && tryController.phase == .recording) {
        model.interrupt()
      }
      // An answer lost to leaving the app is dropped; that try never counts.
      if phase == .background { model.cancelListening() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      _ in
      playback.stop()
      model.interrupt()
    }
    .onAppear { tryController.warmUp() }
    .onDisappear {
      tryController.coolDown()
      mirrorOn = false
      model.interrupt()
      app.faceTracker.stop()
      playback.stop()
    }
    .alert("Cadence needs the microphone", isPresented: micAlert) {
      Button("Open Settings") { gatingSettings = true }
      Button("Not now", role: .cancel) { close() }
    } message: {
      Text("Turn on Microphone for Cadence in Settings so it can listen to each try.")
    }
    .grownUpGate(
      isPresented: $gatingSettings, message: "Turning on the microphone happens in Settings.",
      perform: SystemSettings.open)
    .alert("Show a mirror?", isPresented: $askingForCamera) {
      Button("Turn on the mirror") { mirrorOn = true }
      Button("Not now", role: .cancel) {}
    } message: {
      Text("The front camera shows your child’s lips. Images stay on this iPhone and are never saved.")
    }
  }

  // MARK: Parts

  /// The face: the moving side view of the mouth for this word, or, on a Face ID iPhone
  /// with the mirror on, the child's own face in the same place.
  /// Switching shows the face camera beside the target lips ("Mirror"), or the moving
  /// side view of the mouth for this word.
  @ViewBuilder
  private var visual: some View {
    VStack(spacing: 10) {
      Group {
        if mirrorOn {
          MirrorPanel(tracker: app.faceTracker, soundID: soundID)
        } else if let word = model.word {
          MouthPlayerView(soundID: soundID, word: word, diagramHeight: 180, showsControls: false)
            .id(word.text)
            .frame(maxWidth: .infinity)
        }
      }
      .transition(.opacity)
      if MirrorPanel.isAvailable(app.faceTracker) {
        Picker("View", selection: mirrorChoice) {
          Text("Side view").tag(false)
          Text("Mirror").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 240)
        .disabled(tryController.isBusy)
        .accessibilityIdentifier("visual.mode")
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: mirrorOn)
  }

  private var mirrorChoice: Binding<Bool> {
    Binding(get: { mirrorOn }, set: { on in if on != mirrorOn { toggleMirror() } })
  }

  @ViewBuilder
  private var wordBlock: some View {
    if let word = model.word {
      VStack(spacing: 16) {
        ZStack {
          PracticeWordText(word: word, highlight: highlightColor, size: 64)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: highlightColor)
            // A small, happy bounce for a clear try (the service's most reliable answer).
            .keyframeAnimator(
              initialValue: 1.0, trigger: isClear && !reduceMotion ? model.resultCount : 0
            ) { content, scale in
              content.scaleEffect(scale)
            } keyframes: { _ in
              SpringKeyframe(1.1, duration: 0.16, spring: .snappy)
              SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
            }
          ClearBurst(trigger: isClear ? model.resultCount : 0)
        }
        .padding(.horizontal, Theme.gutter)
        .id(word.text)
        .transition(.wordChange(reduceMotion: reduceMotion))

        GlassEffectContainer(spacing: 10) {
          HStack(spacing: 10) {
            HearButton(word: word.text, disabled: tryController.isBusy) { playback.stop() }
            Button {
              showingHow = true
            } label: {
              Image(systemName: "mouth.fill")
            }
            .buttonStyle(.glassIcon)
            .accessibilityLabel("How to say \(model.sound?.name ?? "it")")
            .accessibilityIdentifier("how")
          }
        }
      }
      .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1), value: word.text)
    }
  }

  @ViewBuilder
  private var stage: some View {
    VStack(spacing: 12) {
      // The live guide needs the room while recording, so the waveform gets shorter.
      VoiceStage(mode: waveMode, levels: tryController.levels, height: showsAcousticGuide ? 40 : 84) {
        EmptyView()
      }
      if showsAcousticGuide {
        AcousticGuideSlot(guide: tryController.acousticGuide, soundID: soundID)
          .transition(.opacity)
      } else if let copy = model.copy, let result = model.result {
        ResultBanner(tone: tone(result.outcome), headline: copy.headline, detail: line(copy, result))
          .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
        if let lips = result.lips { LipLine(result: lips, soundID: soundID) }
        #if DEBUG
          if let debug = model.debugVerdictLine {
            Color.clear.frame(width: 1, height: 1)
              .accessibilityElement()
              .accessibilityLabel(debug)
              .accessibilityIdentifier("debug.verdict")
          }
        #endif
      }
    }
    .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15), value: model.resultCount)
    .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15), value: model.result == nil)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsAcousticGuide)
  }

  @ViewBuilder
  private var controls: some View {
    if countedResult, tryController.phase == .done {
      GlassEffectContainer(spacing: 12) {
        HStack(spacing: 12) {
          Button {
            playback.stop()
            model.again()
          } label: {
            Image(systemName: "arrow.counterclockwise")
          }
          .buttonStyle(GlassIconButtonStyle(size: 54))
          .disabled(model.session.isFinished)
          .accessibilityLabel("Try again")
          .accessibilityIdentifier("again")

          if let recording = tryController.recording {
            Button {
              if playback.isPlaying {
                playback.stop()
              } else {
                app.speaker.stop()
                playback.play(recording.url)
              }
            } label: {
              Image(systemName: playback.isPlaying ? "stop.fill" : "play.fill")
            }
            .buttonStyle(GlassIconButtonStyle(size: 54))
            .accessibilityLabel(playback.isPlaying ? "Stop" : "Play it back")
            .accessibilityIdentifier("playback")
          }

          Button(model.session.isFinished ? "See how it went" : "Next word") {
            playback.stop()
            withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1)) { model.next() }
          }
          .buttonStyle(.primary)
          .accessibilityIdentifier("next")
        }
      }
      // Room between the answer's detail line and the buttons.
      .padding(.top, 16)
      .padding(.bottom, 8)
    } else {
      VStack(spacing: 2) {
        HoldToTalkButton(
          mode: tryController.micMode, level: tryController.level, holdToTalk: holdToTalk,
          start: pressStart, stop: pressEnd, cancel: pressCancel)
        RecordHint(
          mode: tryController.micMode, holdToTalk: holdToTalk, override: hintText,
          cancel: model.cancelListening)
      }
    }
  }

  // MARK: Helpers

  private var waveMode: WaveformView.Mode {
    switch tryController.phase {
    case .recording: return .live
    case .listening: return .analyzing
    case .done:
      guard let outcome = model.result?.outcome, !tryController.levels.isEmpty else { return .idle }
      return .finished(color(tone(outcome)).opacity(0.8))
    case .idle: return .idle
    }
  }

  private var hintText: String? {
    if tryController.recordError { return "The microphone didn’t start. Try again." }
    return hint
  }

  private var micAlert: Binding<Bool> {
    Binding(get: { tryController.micDenied }, set: { tryController.micDenied = $0 })
  }

  /// The latest answer used up a try (so Try again / Next are offered).
  private var countedResult: Bool { model.result?.outcome.countsAsTry == true }

  private var isClear: Bool { model.result?.outcome.isClear == true }

  private var showsAcousticGuide: Bool {
    tryController.phase == .recording
      && tryController.acousticGuide?.supports(soundID: soundID) == true
  }

  /// Teal marks the sound to practice; green a clear try; orange one to try again.
  private var highlightColor: Color {
    switch model.result?.outcome {
    case .clear?: Theme.clear
    case .tryAgain?: Theme.again
    default: Theme.accent
    }
  }

  private func tone(_ outcome: TryOutcome) -> ResultBanner.Tone {
    switch outcome {
    case .clear: .clear
    case .tryAgain: .again
    case .noFeedback: .off
    case .unsure, .notCaught, .differentWord: .neutral
    }
  }

  private func color(_ tone: ResultBanner.Tone) -> Color {
    switch tone {
    case .clear: Theme.clear
    case .again: Theme.again
    case .neutral: Theme.accent
    case .off: Theme.muted
    }
  }

  /// One line under the headline: a specific tip after an error verdict, otherwise the
  /// short detail.
  private func line(_ copy: FeedbackCopy, _ result: TryController.Result) -> String? {
    if result.outcome.isTryAgain, let tip = copy.tip { return tip }
    return copy.detail
  }

  private func pressStart() {
    let id = UUID()
    pressID = id
    hint = nil
    playback.stop()
    Task {
      await model.startRecording { mirrorOn }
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

  private func toggleMirror() {
    if mirrorOn {
      mirrorOn = false
      app.faceTracker.stop()
    } else if !MirrorPanel.simulated,
      AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
    {
      askingForCamera = true
    } else {
      mirrorOn = true
    }
  }
}

/// One line for the lips-and-jaw layer, kept visibly separate from the sound feedback.
struct LipLine: View {
  let result: LipResult
  let soundID: String

  var body: some View {
    Label(text, systemImage: "face.smiling")
      .font(.subheadline)
      .foregroundStyle(Theme.muted)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 6)
      .accessibilityElement(children: .combine)
  }

  private var text: String {
    switch result {
    case .inZone(let look): "Lips: in the zone. \(look)."
    case .moveToward(let hint): "Lips: \(hint)"
    case .couldNotSee: "Lips: couldn’t see clearly that time."
    }
  }
}
