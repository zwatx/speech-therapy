import SwiftUI

/// The big glass microphone. Hold to talk (default), or tap to start and stop when the
/// family turns that on in Settings. VoiceOver can always start and stop with a double tap.
struct HoldToTalkButton: View {
  enum Mode: Equatable { case ready, recording, listening }

  let mode: Mode
  let level: Float
  let holdToTalk: Bool
  /// The finger went down (hold) or a tap while ready.
  let start: () -> Void
  /// The finger lifted (with how long it was held) or a tap while recording (nil).
  let stop: (_ heldFor: TimeInterval?) -> Void
  /// The touch was cancelled by the system (an alert, a call): discard, never submit.
  let cancel: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @State private var pressedAt: Date?
  /// Set when the finger lifts normally, so a cancelled touch can be told apart.
  @State private var endedNormally = false
  /// Resets on its own when the touch ends or is cancelled (an alert, a call).
  @GestureState private var pressing = false
  @ScaledMetric(relativeTo: .largeTitle) private var scaled: CGFloat = 92
  private var size: CGFloat { min(max(scaled, 84), 116) }

  var body: some View {
    ZStack {
      // A halo that grows with the voice.
      Circle()
        .fill(Theme.accent.opacity(0.18))
        .frame(width: size, height: size)
        .scaleEffect(mode == .recording && !reduceMotion ? 1.18 + CGFloat(level) * 0.4 : 1)
        .opacity(mode == .recording ? 1 : 0)
        .animation(.easeOut(duration: 0.1), value: level)
      glyph
        .frame(width: size, height: size)
        .glassEffect(glass, in: Circle())
        // Reacts to the finger right away, before the microphone reports it started.
        .scaleEffect((mode == .recording || pressing) && !reduceMotion ? 1.08 : 1)
        .animation(.spring(duration: 0.2, bounce: 0.3), value: pressing)
        .animation(.spring(duration: 0.3, bounce: 0.35), value: mode)
    }
    .frame(width: size * 1.7, height: size * 1.7)
    .contentShape(Circle())
    .gesture(holdToTalk ? AnyGesture(holdGesture.map { _ in () }) : AnyGesture(tapGesture.map { _ in () }))
    .accessibilityElement()
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(label)
    .accessibilityHint(hint)
    .accessibilityAction { toggle() }
    .accessibilityIdentifier("record")
    .sensoryFeedback(.impact(weight: .medium), trigger: mode == .recording)
    .allowsHitTesting(mode != .listening)
    .onChange(of: pressing) { _, isPressing in pressChanged(isPressing) }
  }

  private var glass: Glass {
    switch mode {
    case .ready: .regular.tint(Theme.accent).interactive()
    case .recording: .regular.tint(Theme.accent).interactive()
    case .listening: .regular
    }
  }

  @ViewBuilder
  private var glyph: some View {
    switch mode {
    case .ready:
      Image(systemName: "mic.fill")
        .font(.system(size: size * 0.36, weight: .semibold))
        .foregroundStyle(Theme.onAccent)
    case .recording:
      Image(systemName: holdToTalk ? "waveform" : "stop.fill")
        .font(.system(size: size * 0.34, weight: .semibold))
        .foregroundStyle(Theme.onAccent)
        .symbolEffect(.variableColor.iterative, isActive: holdToTalk && !reduceMotion)
    case .listening:
      Image(systemName: "waveform")
        .font(.system(size: size * 0.34, weight: .semibold))
        .foregroundStyle(Theme.accent)
        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
    }
  }

  private var label: String {
    switch mode {
    case .ready: "Record"
    case .recording: "Stop"
    case .listening: "Listening"
    }
  }

  private var hint: String {
    switch mode {
    case .ready:
      if voiceOver || !holdToTalk { return "Double-tap, say the word, then double-tap again" }
      return "Hold while you say the word"
    case .recording: return voiceOver || !holdToTalk ? "Double-tap when you’re done" : ""
    case .listening: return ""
    }
  }

  private var holdGesture: some Gesture {
    DragGesture(minimumDistance: 0)
      .updating($pressing) { _, state, _ in state = true }
      .onEnded { _ in endedNormally = true }
  }

  private func pressChanged(_ isPressing: Bool) {
    if isPressing {
      endedNormally = false
      pressedAt = .now
      if mode == .ready { start() }
      return
    }
    // Each press finishes exactly once: a normal lift submits, a cancel discards.
    let held = pressedAt.map { Date.now.timeIntervalSince($0) } ?? 0
    pressedAt = nil
    if endedNormally { stop(held) } else { cancel() }
    endedNormally = false
  }

  private var tapGesture: some Gesture {
    TapGesture().onEnded { toggle() }
  }

  private func toggle() {
    switch mode {
    case .ready: start()
    case .recording: stop(nil)
    case .listening: break
    }
  }
}

/// One short line under the microphone. While the service is still listening after a few
/// seconds, it offers Cancel instead, so a slow or missing answer never strands the child.
struct RecordHint: View {
  static let cancelDelay: Duration = .seconds(3)

  let mode: HoldToTalkButton.Mode
  let holdToTalk: Bool
  var override: String?
  /// Drops the answer still on its way; the try doesn't count.
  var cancel: (() -> Void)?
  @State private var offersCancel = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Text(override ?? text)
      .font(.subheadline.weight(.medium))
      .foregroundStyle(Theme.muted)
      .frame(minHeight: 20)
      .contentTransition(.opacity)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: text)
      .opacity(offersCancel ? 0 : 1)
      .overlay {
        if offersCancel, let cancel {
          Button("Cancel", action: cancel)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .frame(minWidth: 88, minHeight: 44)
            .contentShape(Rectangle())
            .transition(.opacity)
            .accessibilityHint("Stops waiting for feedback. This try won’t count.")
            .accessibilityIdentifier("listening.cancel")
        }
      }
      .task(id: mode) {
        offersCancel = false
        guard mode == .listening, cancel != nil else { return }
        try? await Task.sleep(for: Self.cancelDelay)
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { offersCancel = true }
      }
  }

  private var text: String {
    switch mode {
    case .ready: holdToTalk ? "Hold to talk" : "Tap to talk"
    case .recording: holdToTalk ? "Let go when you’re done" : "Tap when you’re done"
    case .listening: " "
    }
  }
}
