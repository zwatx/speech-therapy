import Foundation
import Observation

/// Records one take from an `AudioCapture`, stopping on its own after a pause or at the limit.
@MainActor
@Observable
public final class TakeRecorder {
  public private(set) var isRecording = false
  /// 0…1 for the live meter.
  public private(set) var level: Float = 0

  @ObservationIgnored let capture: AudioCapture
  @ObservationIgnored private var stopRequested = false

  public init(capture: AudioCapture) { self.capture = capture }

  public func requestPermission() async -> Bool { await capture.requestPermission() }

  /// Records until the endpointer says stop or `stop()` is called. Returns the samples.
  public func record(_ mode: Endpointer.Mode) async throws -> [Float] {
    guard !isRecording else { throw CaptureError.couldNotStart }
    try Task.checkCancellation()
    try capture.start()
    isRecording = true
    stopRequested = false
    defer {
      if !stopRequested { capture.stop() }
      isRecording = false
      level = 0
    }
    var samples: [Float] = []
    var endpointer = Endpointer(mode)
    var fed = 0
    let limit: Double = switch mode {
    case .fixed(let seconds), .untilPause(_, let seconds): seconds
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(limit))
    while true {
      try await Task.sleep(for: .milliseconds(40))
      guard !stopRequested else { throw CancellationError() }
      samples += capture.drain()
      var done = false
      while fed + AudioChecks.frame <= samples.count {
        let db = AudioChecks.frameDB(samples[fed..<fed + AudioChecks.frame])
        level = max(AudioChecks.displayLevel(db), level * 0.7)
        fed += AudioChecks.frame
        if endpointer.feed(frameDB: db) { done = true; break }
      }
      if done { break }
      // A stalled input stream cannot deliver the frames needed by the endpointer.
      if ContinuousClock.now >= deadline {
        // The last hardware buffer may still be in flight. Accept up to 100 ms of
        // callback latency, while rejecting an empty or materially truncated stream.
        guard fed > 0, endpointer.elapsed >= limit - 0.1 else { throw CaptureError.noInput }
        break
      }
    }
    return Array(samples.prefix(fed))
  }

  /// Ends the current take early (the adult or child tapped again).
  public func stop() {
    stopRequested = true
    if isRecording { capture.stop() }
  }
}
