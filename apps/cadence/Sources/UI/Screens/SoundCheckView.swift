import AVFoundation
import SwiftUI

/// The sound check, presented full screen: a short intro, twelve words, then results.
struct SoundCheckView: View {
  @Environment(AppModel.self) private var app
  @State private var model: SoundCheckModel?

  var body: some View {
    Group {
      if let model {
        SoundCheckContent(model: model, close: close)
      } else {
        Theme.paper.ignoresSafeArea()
      }
    }
    .onAppear { if model == nil { model = SoundCheckModel(app: app) } }
  }

  private func close() {
    model?.close()
    app.cover = nil
  }
}

private struct SoundCheckContent: View {
  @Environment(AppModel.self) private var app
  let model: SoundCheckModel
  let close: () -> Void
  @State private var choosingSound = false
  @State private var pickedSound: String?
  @State private var confirmingClose = false

  var body: some View {
    Group {
      switch model.stage {
      case .intro:
        CheckIntro(
          name: model.name, firstTime: model.isFirstCheck,
          begin: { Task { await model.begin() } }, close: close)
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

  var body: some View {
    VStack(spacing: 0) {
      Spacer()
      VStack(spacing: 14) {
        Text(name.map { "All done, \($0)!" } ?? "All done!")
          .font(.system(.largeTitle, design: .serif).weight(.medium))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        Text("Hand the phone back to a grown-up.")
          .font(.title3)
          .foregroundStyle(Theme.muted)
          .multilineTextAlignment(.center)
      }
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, Theme.gutter)
      Spacer()
      Button("See what we heard", action: next)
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

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      TopBar(close: close) { EmptyView() }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text(firstTime ? "Sound check" : "Check again")
            .font(.system(.largeTitle, design: .serif).weight(.medium))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 24)
          Text("Hand the phone to \(name ?? "your child").")
            .font(.title3)
            .foregroundStyle(Theme.muted)
            .padding(.top, 8)

          if firstTime {
            VStack(alignment: .leading, spacing: 18) {
              step(1, "Tap the red button.")
              step(2, "Say the word on the screen.")
              step(3, "Tap again to stop.")
            }
            .padding(.top, 40)
            Text("Tap Hear it if a word is new. There are no wrong answers here.")
              .font(.body)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.top, 40)
          } else {
            Text("The same twelve words as before, so you can see what has changed.")
              .font(.body)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.top, 32)
          }
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, Theme.gutter)
      }
      Button("Begin", action: begin)
        .buttonStyle(.primary)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, 12)
        .accessibilityIdentifier("check.begin")
    }
    .page()
  }

  private func step(_ number: Int, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 16) {
      Text("\(number)")
        .font(.serif(.title2))
        .foregroundStyle(Theme.accent)
        .frame(minWidth: 24, alignment: .leading)
        .accessibilityHidden(true)
      Text(text).font(.title3)
    }
  }
}

private struct CheckWordStep: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let model: SoundCheckModel
  let close: () -> Void

  private var tryController: TryController { model.tryController }

  var body: some View {
    VStack(spacing: 0) {
      TopBar(close: close) {
        HStack(spacing: 12) {
          ProgressView(value: model.check.progress)
            .tint(Theme.ink)
            .frame(maxWidth: 140)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.check.progress)
          Text("\(min(model.check.index + 1, model.check.words.count)) of \(model.check.words.count)")
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
      }
      .overlay(alignment: .trailing) {
        // Far from the record button, so it can't be hit by accident.
        Button("Skip", action: model.skip)
          .buttonStyle(QuietButtonStyle(color: Theme.muted))
          .font(.subheadline)
          .padding(.trailing, 16)
          .disabled(tryController.isBusy)
          .accessibilityLabel("Skip this word")
          .accessibilityIdentifier("skip")
      }

      Spacer(minLength: 24)

      if let word = model.word {
        VStack(spacing: 20) {
          PracticeWordText(word: word, highlight: Theme.ink)
            .id(word.text)
            .transition(.wordChange(reduceMotion: reduceMotion))
          Button {
            app.speaker.say(word.text)
          } label: {
            Label("Hear it", systemImage: "speaker.wave.2.fill")
          }
          .buttonStyle(PillButtonStyle(active: app.speaker.isSpeaking))
          .disabled(tryController.isBusy)
          .accessibilityIdentifier("hear")
        }
        .padding(.horizontal, Theme.gutter)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.1), value: word.text)
      }

      Group {
        if case .again(let copy) = model.stage {
          HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text(copy.headline).font(.headline).fixedSize(horizontal: false, vertical: true)
              if let detail = copy.detail {
                Text(detail).font(.body).fixedSize(horizontal: false, vertical: true)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ReadAloudButton(text: copy.spoken, disabled: tryController.isBusy)
          }
          .foregroundStyle(Theme.ink)
          .transition(.opacity)
          .accessibilityIdentifier("check.again")
        } else {
          Text(" ").font(.headline).hidden()
        }
      }
      .frame(minHeight: 64)
      .padding(.horizontal, Theme.gutter)
      .padding(.top, 16)

      Spacer(minLength: 24)

      VStack(spacing: 8) {
        RecordControl(mode: mode, level: tryController.level, action: toggle)
        Text(caption)
          .font(.subheadline)
          .foregroundStyle(Theme.muted)
          .frame(minHeight: 20)
      }
      .padding(.bottom, 16)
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
      if phase == .background || (phase == .inactive && tryController.phase == .recording) { model.interrupt() }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      _ in model.interrupt()
    }
    .alert(
      "Cadence needs the microphone",
      isPresented: Binding(get: { tryController.micDenied }, set: { tryController.micDenied = $0 })
    ) {
      Button("Open Settings") {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
      }
      Button("Not now", role: .cancel) { close() }
    } message: {
      Text("Turn on Microphone for Cadence in Settings so it can listen to each word.")
    }
  }

  private var mode: RecordControl.Mode {
    switch tryController.phase {
    case .recording: .recording
    case .listening: .listening
    default: .ready
    }
  }

  private var caption: String {
    switch tryController.phase {
    case .recording: "Listening… tap to stop"
    case .listening: "One moment"
    default: tryController.recordError ? "The microphone didn’t start. Try again." : "Tap and say the word"
    }
  }

  private func toggle() {
    Task {
      if tryController.phase == .recording {
        await model.stopRecording()
      } else {
        await model.startRecording()
      }
    }
  }
}

/// Close button on the left, optional content in the middle.
struct TopBar<Center: View>: View {
  let close: () -> Void
  @ViewBuilder var center: () -> Center

  var body: some View {
    ZStack {
      center()
      HStack {
        Button(action: close) {
          Image(systemName: "xmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Close")
        .accessibilityIdentifier("close")
        Spacer()
      }
    }
    .padding(.horizontal, 8)
    .frame(minHeight: 52)
  }
}

/// Shown when the feedback service can't be reached before a sound check.
struct ServiceDownView: View {
  let retry: () -> Void
  let chooseSound: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      TopBar(close: close) { EmptyView() }
      Spacer()
      VStack(alignment: .leading, spacing: 12) {
        Text("Cadence can’t listen right now")
          .font(.serif(.title, weight: .medium))
          .accessibilityAddTraits(.isHeader)
        Text(
          "The sound check needs the feedback service, and it isn’t answering. You can still practice any sound: record, play it back, and compare."
        )
        .font(.body)
        .foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, Theme.gutter)
      Spacer()
      VStack(spacing: 4) {
        Button("Try again", action: retry).buttonStyle(.primary)
        Button("Practice without feedback", action: chooseSound).buttonStyle(.quiet)
      }
      .padding(.horizontal, Theme.gutter)
      .padding(.bottom, 12)
    }
    .page()
  }
}
