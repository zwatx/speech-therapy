import AVFoundation
import SwiftUI

/// A ten-try practice session, presented full screen.
struct PracticeView: View {
  @Environment(AppModel.self) private var app
  let soundID: String
  @State private var model: PracticeModel?

  var body: some View {
    Group {
      if let model {
        switch model.stage {
        case .word: PracticeWordScreen(model: model, close: close)
        case .finished:
          SessionSummaryView(model: model, done: close) {
            model.close()
            self.model = PracticeModel(app: app, soundID: soundID)
          }
        }
      } else {
        Theme.paper.ignoresSafeArea()
      }
    }
    .background(Theme.paper.ignoresSafeArea())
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
  let model: PracticeModel
  let close: () -> Void
  @State private var showingHow = false
  @State private var mirrorOn = false
  @State private var askingForCamera = false
  @State private var playback = Playback()

  private var tryController: TryController { model.tryController }
  private var soundID: String { model.session.soundID }

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) {
        TryDots(outcomes: model.session.tries.map(\.outcome), goal: model.session.goal)
      }
      .overlay(alignment: .trailing) { topActions }

      ScrollView {
        VStack(spacing: 0) {
          if mirrorOn { MirrorPanel(tracker: app.faceTracker, soundID: soundID) }
          wordBlock.padding(.top, mirrorOn ? 20 : 40)
          if showsAcousticGuide {
            liveGuide.padding(.top, 32)
          } else if showsReference {
            reference.padding(.top, 28)
          }
          feedback.padding(.top, 28)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 16)
      }
      .scrollBounceBehavior(.basedOnSize)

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
        .background(Theme.paper)
        .navigationTitle("How to make \(model.sound?.name ?? "it")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { showingHow = false } }
        }
      }
      .presentationDetents([.medium, .large])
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
      if result != nil, let copy = model.copy { Announce.say(copy.headline) }
    }
    // A call, Siri or leaving the app ends a recording; it never counts as a try.
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { playback.stop() }
      if phase == .background || (phase == .inactive && tryController.phase == .recording) { model.interrupt() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      _ in
      playback.stop()
      model.interrupt()
    }
    .onDisappear {
      mirrorOn = false
      model.interrupt()
      app.faceTracker.stop()
      playback.stop()
    }
    .alert("Cadence needs the microphone", isPresented: micAlert) {
      Button("Open Settings", action: openSettings)
      Button("Not now", role: .cancel) { close() }
    } message: {
      Text("Turn on Microphone for Cadence in Settings so it can listen to each try.")
    }
    .alert("Show a mirror?", isPresented: $askingForCamera) {
      Button("Turn on the mirror") { startMirror() }
      Button("Not now", role: .cancel) {}
    } message: {
      Text(
        "For a grown-up: the mirror uses the front camera so your child can watch their lips. Camera images stay on this iPhone and are never saved. iOS will ask for permission next."
      )
    }
  }

  // MARK: Parts

  private var topActions: some View {
    HStack(spacing: 0) {
      if app.faceTracker.isSupported {
        Button(action: toggleMirror) {
          Image(systemName: mirrorOn ? "face.smiling.inverse" : "face.smiling")
            .font(.title3)
            .foregroundStyle(Theme.ink)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(mirrorOn ? "Hide mirror" : "Show mirror")
      }
      // Far from the record button, so it can't be hit by accident.
      Button("Skip") {
        playback.stop()
        withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1)) { model.next() }
      }
      .buttonStyle(QuietButtonStyle(color: Theme.muted))
      .font(.subheadline)
      .padding(.horizontal, 8)
      .disabled(tryController.isBusy || countedResult)
      .opacity(countedResult ? 0 : 1)
      .accessibilityIdentifier("skip")
    }
    .padding(.trailing, 4)
  }

  @ViewBuilder
  private var wordBlock: some View {
    if let word = model.word {
      VStack(spacing: 14) {
        ZStack {
          PracticeWordText(word: word, highlight: highlightColor)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: highlightColor)
            // A small, happy bounce for a clear try (the service's most reliable answer).
            .keyframeAnimator(
              initialValue: 1.0, trigger: isClear && !reduceMotion ? model.resultCount : 0
            ) { content, scale in
              content.scaleEffect(scale)
            } keyframes: { _ in
              SpringKeyframe(1.08, duration: 0.16, spring: .snappy)
              SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
            }
          ClearBurst(trigger: isClear ? model.resultCount : 0)
        }
        .id(word.text)
        .transition(.wordChange(reduceMotion: reduceMotion))

        Text("\(word.sound?.name ?? "") \(word.position.phrase)")
          .font(.subheadline)
          .foregroundStyle(Theme.muted)

        HStack(spacing: 10) {
          Button {
            playback.stop()
            app.speaker.say(word.text)
          } label: {
            Label("Hear it", systemImage: "speaker.wave.2.fill")
          }
          .buttonStyle(PillButtonStyle(active: app.speaker.isSpeaking))
          // The example voice must never be recorded as the child's try.
          .disabled(tryController.isBusy)
          .accessibilityIdentifier("hear")
          if !showsReference {
            Button {
              showingHow = true
            } label: {
              Label("How", systemImage: "mouth")
            }
            .buttonStyle(.pill)
            .accessibilityLabel("How to make this sound")
          }
        }
      }
      .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1), value: word.text)
    }
  }

  private var showsReference: Bool {
    !mirrorOn && !countedResult && tryController.phase != .listening
      && !(tryController.phase == .recording && showsAcousticGuide)
  }

  /// Before a try: how the sound is usually made, moving into place, with the word's sounds
  /// to watch one by one and the cue in one line.
  private var reference: some View {
    let cue = SoundGuides.guide(for: soundID).howTo
    return VStack(spacing: 10) {
      MouthPlayerView(soundID: soundID, word: model.word)
        .id(model.word?.text)
      HStack(alignment: .top, spacing: 10) {
        Text(cue)
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        ReadAloudButton(text: cue, label: "Read how to make it", disabled: tryController.isBusy)
      }
      .padding(.top, 6)
    }
    .transition(.opacity)
  }

  private var showsAcousticGuide: Bool {
    tryController.phase == .recording
      && tryController.acousticGuide?.supports(soundID: soundID) == true
  }

  private var liveGuide: some View {
    AcousticGuideSlot(guide: tryController.acousticGuide, soundID: soundID)
      .transition(.opacity)
  }

  @ViewBuilder
  private var feedback: some View {
    if let copy = model.copy, let result = model.result {
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .top, spacing: 10) {
          Text(copy.headline)
            .font(.serif(.title2, weight: .medium))
            .foregroundStyle(result.outcome.isClear ? Theme.clear : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("feedback.headline")
          ReadAloudButton(text: copy.spoken, disabled: tryController.isBusy)
            .accessibilityIdentifier("feedback.read")
        }
        if let detail = copy.detail {
          Text(detail).font(.body).fixedSize(horizontal: false, vertical: true)
        }
        if result.outcome.isClear, model.session.clearStreak >= 3 {
          Text("\(model.session.clearStreak) clear in a row.")
            .font(.body)
            .foregroundStyle(Theme.muted)
        }
        if let tip = copy.tip {
          Text(tip)
            .font(.body)
            .foregroundStyle(Theme.ink)
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
              // Ochre only beside an error verdict; a reminder after "not clear" stays neutral.
              Rectangle().fill(result.outcome.isTryAgain ? Theme.again : Theme.faint)
                .frame(width: 2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
        }
        if let lips = result.lips { LipLine(result: lips, soundID: soundID) }
        if let debug = model.debugVerdictLine {
          Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(debug)
            .accessibilityIdentifier("debug.verdict")
        }
        if result.outcome.countsAsTry, let recording = tryController.recording {
          Button {
            if playback.isPlaying {
              playback.stop()
            } else {
              app.speaker.stop()
              playback.play(recording.url)
            }
          } label: {
            Label(
              playback.isPlaying ? "Stop" : "Play it back",
              systemImage: playback.isPlaying ? "stop.fill" : "play.fill")
          }
          .buttonStyle(.pill)
          .padding(.top, 6)
          .accessibilityIdentifier("playback")
        }
      }
      .foregroundStyle(Theme.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
      .accessibilityElement(children: .contain)
    } else if tryController.phase == .listening {
      Text("Listening…")
        .font(.body)
        .foregroundStyle(Theme.muted)
        .frame(maxWidth: .infinity)
    }
  }

  @ViewBuilder
  private var controls: some View {
    if countedResult, tryController.phase == .done {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { tryAgainButton; nextButton }
        VStack(spacing: 8) { nextButton; tryAgainButton }
      }
      .padding(.top, 8)
    } else {
      // Nothing usable was heard (or no try yet): recording stays the main action.
      VStack(spacing: 6) {
        RecordControl(mode: recordMode, level: tryController.level, action: toggle)
        Text(caption)
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .frame(minHeight: 20)
      }
    }
  }

  private var tryAgainButton: some View {
    Button {
      playback.stop()
      model.again()
    } label: {
      Label("Try again", systemImage: "arrow.counterclockwise")
    }
    .buttonStyle(.secondary)
    .disabled(model.session.isFinished)
    .accessibilityIdentifier("again")
  }

  private var nextButton: some View {
    Button(model.session.isFinished ? "See how it went" : "Next word") {
      playback.stop()
      withAnimation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1)) { model.next() }
    }
    .buttonStyle(.primary)
    .accessibilityIdentifier("next")
  }

  // MARK: Helpers

  private var micAlert: Binding<Bool> {
    Binding(get: { tryController.micDenied }, set: { tryController.micDenied = $0 })
  }

  /// The latest answer used up a try (so Try again / Next are offered).
  private var countedResult: Bool { model.result?.outcome.countsAsTry == true }

  private var isClear: Bool { model.result?.outcome.isClear == true }

  /// Tomato marks the sound to practice; green a clear try; ochre one to try again.
  private var highlightColor: Color {
    switch model.result?.outcome {
    case .clear?: Theme.clear
    case .tryAgain?: Theme.again
    default: Theme.accent
    }
  }

  private var recordMode: RecordControl.Mode {
    switch tryController.phase {
    case .recording: .recording
    case .listening: .listening
    default: .ready
    }
  }

  private var caption: String {
    switch tryController.phase {
    case .recording: return "Listening… tap to stop"
    case .listening: return "One moment"
    default:
      if tryController.recordError { return "The microphone didn’t start. Try again." }
      if model.result != nil { return "Tap and try again" }
      return "Tap and say the word"
    }
  }

  private func toggle() {
    Task {
      if tryController.phase == .recording {
        await model.stopRecording()
      } else {
        playback.stop()
        await model.startRecording { mirrorOn }
      }
    }
  }

  private func toggleMirror() {
    if mirrorOn {
      mirrorOn = false
      app.faceTracker.stop()
    } else if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
      askingForCamera = true
    } else {
      startMirror()
    }
  }

  private func startMirror() {
    mirrorOn = true
  }

  private func openSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
  }
}

/// One line for the lips-and-jaw layer, kept visibly separate from the sound feedback.
struct LipLine: View {
  let result: LipResult
  let soundID: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "face.smiling")
          .foregroundStyle(Theme.muted)
          .accessibilityHidden(true)
        Text(text).font(.subheadline)
      }
      if case .couldNotSee = result {
      } else if let caveat = MouthTargets.target(for: soundID)?.caveat {
        Text(caveat)
          .font(.footnote)
          .foregroundStyle(Theme.muted)
          .padding(.leading, 26)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.top, 6)
    .accessibilityElement(children: .combine)
  }

  private var text: String {
    switch result {
    case .inZone(let look): "Your lips: in the zone. \(look)."
    case .moveToward(let hint): "Your lips: \(hint)"
    case .couldNotSee: "Your lips: couldn’t see clearly that time."
    }
  }
}
