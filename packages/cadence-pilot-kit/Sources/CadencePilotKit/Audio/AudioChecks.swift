import Foundation

/// On-device checks on raw 16 kHz samples. These are recording heuristics (was anything
/// heard, did it clip), never a judgment of the speech. Thresholds are fixed constants so a
/// session behaves the same for every child.
public enum AudioChecks {
  public static let frame = 320  // 20 ms at 16 kHz
  /// A 20 ms frame louder than this counts as sound.
  public static let soundDB: Float = -42
  /// A frame quieter than this counts as silence for auto-stop.
  public static let silenceDB: Float = -48
  /// A sample at or above this magnitude counts as clipped.
  public static let clipLevel: Float = 0.999
  /// More than this share of clipped samples makes a take unusable.
  public static let clipShare: Double = 0.001
  /// A usable take has at least this much sound.
  public static let minSound: Double = 0.15

  public static func frameDB(_ samples: ArraySlice<Float>) -> Float {
    guard !samples.isEmpty else { return -120 }
    var sum: Float = 0
    for s in samples { sum += s * s }
    return 20 * log10(max((sum / Float(samples.count)).squareRoot(), 1e-6))
  }

  public static func framesDB(_ samples: [Float]) -> [Float] {
    stride(from: 0, to: samples.count, by: frame).map {
      frameDB(samples[$0..<min($0 + frame, samples.count)])
    }
  }

  public static func clippedShare(_ samples: [Float]) -> Double {
    guard !samples.isEmpty else { return 0 }
    return Double(samples.lazy.filter { abs($0) >= clipLevel }.count) / Double(samples.count)
  }

  public enum TakeQuality: String, Equatable, Sendable {
    case usable, tooQuiet, clipped
  }

  /// Whether a spoken take can be kept, or must be re-asked (`retry_unusable`).
  public static func takeQuality(_ samples: [Float]) -> TakeQuality {
    if clippedShare(samples) > clipShare { return .clipped }
    let sound = Double(framesDB(samples).filter { $0 > soundDB }.count) * Double(frame) / Double(WAV.sampleRate)
    return sound < minSound ? .tooQuiet : .usable
  }

  public enum MicLevel: String, Equatable, Sendable {
    case tooQuiet, ok, tooLoud
  }

  /// The mic check: a few seconds of the child saying "ahh".
  public static func micLevel(_ samples: [Float]) -> MicLevel {
    let peak = framesDB(samples).max() ?? -120
    if clippedShare(samples) > clipShare || peak > -3 { return .tooLoud }
    if peak < -32 { return .tooQuiet }
    return .ok
  }

  /// 0…1 display level for a frame, mapping -60…0 dBFS.
  public static func displayLevel(_ db: Float) -> Float {
    min(max((db + 60) / 60, 0), 1)
  }
}

/// Decides when to stop a take: after sound followed by a pause, or at the time limit.
public struct Endpointer: Sendable {
  public enum Mode: Equatable, Sendable {
    /// Speech: stop after sound then `pause` seconds of silence, or at `limit`.
    case untilPause(pause: Double, limit: Double)
    /// Record a fixed length (the quiet-room check).
    case fixed(Double)
  }

  public static let speech = Mode.untilPause(pause: 0.8, limit: 5)
  public static let clap = Mode.untilPause(pause: 0.6, limit: 3)
  public static let quietRoom = Mode.fixed(2)

  public let mode: Mode
  private var frames = 0
  private var loudRun = 0
  private var heard = false
  private var quietRun = 0

  public init(_ mode: Mode) { self.mode = mode }

  public var elapsed: Double { Double(frames * AudioChecks.frame) / Double(WAV.sampleRate) }

  /// Feeds one 20 ms frame level; returns true when recording should stop.
  public mutating func feed(frameDB db: Float) -> Bool {
    frames += 1
    switch mode {
    case .fixed(let seconds):
      return elapsed >= seconds
    case .untilPause(let pause, let limit):
      loudRun = db > AudioChecks.soundDB ? loudRun + 1 : 0
      if loudRun >= 3 { heard = true }  // 60 ms of sound
      quietRun = db < AudioChecks.silenceDB ? quietRun + 1 : 0
      let pauseFrames = Int(pause * Double(WAV.sampleRate) / Double(AudioChecks.frame))
      return elapsed >= limit || (heard && quietRun >= pauseFrames)
    }
  }
}
