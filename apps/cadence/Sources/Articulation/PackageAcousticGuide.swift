import AVFoundation
import CadenceAcousticGuide
import SwiftUI

/// Adapts the CadenceAcousticGuide package to the app's `AcousticGuide` seam.
/// Shown for R, S, SH and TH. Z and ZH could reuse the S and SH guides later, but the
/// package's bands are for the voiceless sounds, so they are left out for now.
@Observable
final class PackageAcousticGuide: AcousticGuide {
  private(set) var target: TargetSound?
  private(set) var latestFrame: AcousticFrame?
  private(set) var childAge: Double = 8

  @ObservationIgnored private var analyzer = AcousticGuideAnalyzer()
  @ObservationIgnored private var streamTask: Task<Void, Never>?

  static func target(for soundID: String) -> TargetSound? {
    switch soundID {
    case "r": .r
    case "s": .s
    case "sh": .sh
    case "th": .th
    default: nil
    }
  }

  func supports(soundID: String) -> Bool { Self.target(for: soundID) != nil }

  func begin(soundID: String, age: Int?) {
    guard let target = Self.target(for: soundID) else { return }
    self.target = target
    analyzer = AcousticGuideAnalyzer()
    analyzer.targetSound = target
    childAge = Double(age ?? 8)
    analyzer.childAge = childAge
    analyzer.reset()
    latestFrame = nil
    streamTask?.cancel()
    let stream = analyzer.makeFrameStream(bufferingPolicy: .bufferingNewest(1))
    streamTask = Task { [weak self] in
      var lastShown = Date.distantPast
      for await frame in stream {
        // Frames arrive about 100 times a second; the screen needs about 30.
        guard !Task.isCancelled else { return }
        let now = Date.now
        guard now.timeIntervalSince(lastShown) >= 1.0 / 30 else { continue }
        lastShown = now
        self?.latestFrame = frame
      }
    }
  }

  func makeBufferSink() -> @Sendable (AVAudioPCMBuffer) -> Void {
    Self.sink(analyzer)
  }

  /// Built outside the main actor: the closure runs on the audio render thread.
  private nonisolated static func sink(_ analyzer: AcousticGuideAnalyzer)
    -> @Sendable (AVAudioPCMBuffer) -> Void
  {
    let queue = DispatchQueue(label: "cadence.acoustic-guide")
    let available = DispatchSemaphore(value: 1)
    return { buffer in
      guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0,
        available.wait(timeout: .now()) == .success else { return }
      let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
      let rate = buffer.format.sampleRate
      queue.async {
        defer { available.signal() }
        _ = analyzer.process(samples: samples, sampleRate: rate)
      }
    }
  }

  func end() {
    streamTask?.cancel()
    streamTask = nil
  }

  func meter() -> AnyView { AnyView(PackageGuideMeter(guide: self)) }
}

private struct PackageGuideMeter: View {
  let guide: PackageAcousticGuide

  var body: some View {
    if let target = guide.target {
      VStack(alignment: .leading, spacing: 8) {
        // The band matches the child's age before the first frame arrives, too.
        AcousticGuideMeter(
          targetSound: target, frame: guide.latestFrame,
          defaultTargetBand: AcousticThresholds.default.normalizedTargetBand(
            for: target, childAge: guide.childAge, calibration: nil))
          .accessibilityIdentifier("acoustic-guide")
        Text("A guide to watch while you practice, not a score.")
          .font(.footnote)
          .foregroundStyle(Theme.muted)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
