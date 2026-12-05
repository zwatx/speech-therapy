import SwiftUI

/// The voice, drawn as rounded bars. It replaces every "Listening…" and spinner: the bars
/// breathe while waiting, roll with the voice while recording, and a light sweeps across the
/// frozen recording while the service listens.
struct WaveformView: View {
  enum Mode: Equatable {
    /// Waiting for a try: a gentle resting wave.
    case idle
    /// Recording: the latest levels, newest on the right.
    case live
    /// The service is listening to the recording.
    case analyzing
    /// The answer is in: the recording, tinted.
    case finished(Color)
  }

  let mode: Mode
  /// Meter levels, 0…1, oldest first.
  let levels: [Float]

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let barWidth: CGFloat = 5
  private let gap: CGFloat = 4

  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: !animates)) { context in
      Canvas { canvas, size in
        draw(in: &canvas, size: size, time: context.date.timeIntervalSinceReferenceDate)
      }
    }
    .accessibilityElement()
    .accessibilityLabel(accessibilityText)
    .accessibilityIdentifier("waveform")
  }

  private var animates: Bool {
    switch mode {
    case .idle, .analyzing: !reduceMotion
    case .live: true
    case .finished: false
    }
  }

  private var accessibilityText: String {
    switch mode {
    case .idle: "Ready to record"
    case .live: "Recording"
    case .analyzing: "Listening to your try"
    case .finished: "Your recording"
    }
  }

  private func draw(in canvas: inout GraphicsContext, size: CGSize, time: TimeInterval) {
    let count = max(8, Int((size.width + gap) / (barWidth + gap)))
    let totalWidth = CGFloat(count) * (barWidth + gap) - gap
    let x0 = (size.width - totalWidth) / 2
    let mid = size.height / 2
    let maxHalf = size.height / 2
    let heights = barHeights(count: count, time: time)
    let sweep = (time.truncatingRemainder(dividingBy: 1.4)) / 1.4

    for index in 0..<count {
      let x = x0 + CGFloat(index) * (barWidth + gap)
      let half = max(barWidth / 2, heights[index] * maxHalf)
      let rect = CGRect(x: x, y: mid - half, width: barWidth, height: half * 2)
      let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
      canvas.fill(path, with: .color(color(index: index, count: count, sweep: sweep)))
    }
  }

  private func color(index: Int, count: Int, sweep: Double) -> Color {
    let position = Double(index) / Double(max(count - 1, 1))
    switch mode {
    case .idle:
      return Theme.accent.opacity(0.35)
    case .live:
      return position > 0.5 ? Theme.accent : Theme.accent
    case .analyzing:
      if reduceMotion { return Theme.accent.opacity(0.7) }
      let distance = abs(position - sweep)
      let glow = max(0, 1 - distance * 6)
      return Theme.accent.opacity(0.3 + 0.7 * glow)
    case .finished(let tint):
      return tint
    }
  }

  private func barHeights(count: Int, time: TimeInterval) -> [CGFloat] {
    switch mode {
    case .idle:
      let still = reduceMotion ? 0 : time
      return (0..<count).map { i in
        let phase = Double(i) / Double(count) * .pi * 2
        let wave = (sin(phase * 1.5 + still * 2.2) + 1) / 2
        let envelope = sin(Double(i) / Double(max(count - 1, 1)) * .pi)
        return CGFloat(0.06 + 0.16 * wave * envelope)
      }
    case .live:
      let recent = levels.suffix(count).map(Self.height)
      return Array(repeating: 0, count: count - recent.count) + recent
    case .analyzing, .finished:
      return Self.resample(levels, to: count).map(Self.height)
    }
  }

  /// Meter level to bar height: quiet rooms stay low, speech fills the bar.
  static func height(_ level: Float) -> CGFloat {
    let lifted = max(0, min(1, (Double(level) - 0.25) / 0.65))
    return CGFloat(pow(lifted, 1.3))
  }

  /// Fits a recording to `count` bars, keeping each slice's peak.
  static func resample(_ levels: [Float], to count: Int) -> [Float] {
    guard !levels.isEmpty, count > 0 else { return Array(repeating: 0, count: count) }
    return (0..<count).map { bar in
      let start = bar * levels.count / count
      let end = max(start + 1, (bar + 1) * levels.count / count)
      return levels[start..<min(end, levels.count)].max() ?? 0
    }
  }
}

#Preview {
  VStack(spacing: 24) {
    WaveformView(mode: .idle, levels: [])
    WaveformView(mode: .live, levels: (0..<60).map { Float(0.3 + 0.6 * abs(sin(Double($0) / 5))) })
    WaveformView(mode: .analyzing, levels: (0..<60).map { Float(0.3 + 0.6 * abs(sin(Double($0) / 5))) })
    WaveformView(mode: .finished(Theme.clear), levels: (0..<60).map { Float(0.3 + 0.6 * abs(sin(Double($0) / 5))) })
  }
  .frame(height: 400)
  .padding()
}
