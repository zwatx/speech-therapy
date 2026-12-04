import SwiftUI

/// The big round record button. Tap to start, tap to stop. While recording, a ring breathes
/// with the voice; while the service listens, it shows a quiet spinner.
struct RecordControl: View {
  enum Mode: Equatable { case ready, recording, listening }

  let mode: Mode
  let level: Float
  var startLabel = "Record"
  let action: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .largeTitle) private var scaled: CGFloat = 76
  private var size: CGFloat { min(max(scaled, 72), 104) }

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle()
          .fill(Theme.accent.opacity(0.14))
          .frame(width: size + 28, height: size + 28)
          .scaleEffect(mode == .recording && !reduceMotion ? 1 + CGFloat(level) * 0.28 : 1)
          .animation(.easeOut(duration: 0.08), value: level)
        Circle()
          .fill(mode == .listening ? Theme.faint : Theme.accent)
          .frame(width: size, height: size)
        glyph
      }
      .frame(width: size + 40, height: size + 40)
      .contentShape(Circle())
    }
    .buttonStyle(PressScaleStyle())
    .disabled(mode == .listening)
    .accessibilityLabel(label)
    .accessibilityIdentifier("record")
    .sensoryFeedback(.impact(weight: .medium), trigger: mode == .recording)
  }

  @ViewBuilder
  private var glyph: some View {
    switch mode {
    case .ready:
      Image(systemName: "mic.fill")
        .font(.system(size: size * 0.36, weight: .semibold))
        .foregroundStyle(Theme.onAccent)
    case .recording:
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(Theme.onAccent)
        .frame(width: size * 0.3, height: size * 0.3)
    case .listening:
      ProgressView().tint(Theme.onAccent).controlSize(.large)
    }
  }

  private var label: String {
    switch mode {
    case .ready: startLabel
    case .recording: "Stop"
    case .listening: "Listening"
    }
  }
}

struct PressScaleStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
      .animation(.spring(duration: 0.2, bounce: 0.3), value: configuration.isPressed)
  }
}

/// A small burst of dots for a clear try. Plays once per trigger; skipped with Reduce Motion.
struct ClearBurst: View {
  let trigger: Int
  @State private var progress: CGFloat = 1
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      ForEach(0..<12, id: \.self) { i in
        let angle = Double(i) / 12 * 2 * .pi + 0.2
        let reach: CGFloat = i.isMultiple(of: 2) ? 58 : 42
        Circle()
          .fill(i.isMultiple(of: 3) ? Theme.accent : Theme.clear)
          .frame(width: i.isMultiple(of: 2) ? 7 : 5, height: i.isMultiple(of: 2) ? 7 : 5)
          .offset(x: cos(angle) * reach * progress * 1.6, y: sin(angle) * reach * progress)
          .opacity(Double(1 - progress) * 1.6)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onChange(of: trigger) {
      guard !reduceMotion else { return }
      progress = 0
      withAnimation(.easeOut(duration: 0.75)) { progress = 1 }
    }
  }
}
