@preconcurrency import AVFoundation
import Foundation

/// A source of 16 kHz mono float samples.
@MainActor
public protocol AudioCapture: AnyObject {
  func requestPermission() async -> Bool
  func start() throws
  /// Samples captured since the last call.
  func drain() -> [Float]
  func stop()
}

public enum CaptureError: Error { case noInput, couldNotStart }

/// Sets up the shared audio session once for the whole pilot: play and record, measurement
/// mode so the input is not processed (no automatic gain or noise suppression).
/// Activation runs off the main thread (it can block) in a serial queue with deactivation.
@MainActor
enum PilotAudioSession {
  private static let queue = DispatchQueue(label: "CadencePilotKit.audio-session")

  static func activate() async throws {
    #if os(iOS)
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        queue.async {
          do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try session.setActive(true)
            continuation.resume()
          } catch { continuation.resume(throwing: error) }
        }
      }
    #endif
  }

  static func deactivate() {
    #if os(iOS)
      queue.async {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      }
    #endif
  }
}

/// The built-in microphone through AVAudioEngine, resampled to 16 kHz mono. Nothing else is
/// applied to the signal.
@MainActor
public final class MicrophoneCapture: AudioCapture {
  private let engine = AVAudioEngine()
  private var sink: SampleSink?

  public init() {}

  public func requestPermission() async -> Bool {
    await AVAudioApplication.requestRecordPermission()
  }

  public func start() throws {
    stop()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
    let sink = try SampleSink(inputFormat: format)
    input.installTap(onBus: 0, bufferSize: 1024, format: format, block: sink.tapBlock())
    engine.prepare()
    do { try engine.start() } catch {
      input.removeTap(onBus: 0)
      throw CaptureError.couldNotStart
    }
    self.sink = sink
  }

  public func drain() -> [Float] { sink?.drain() ?? [] }

  public func stop() {
    guard sink != nil else { return }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    sink = nil
  }
}

/// Runs on the audio render thread; state is guarded by `lock`.
final class SampleSink: @unchecked Sendable {
  private let lock = NSLock()
  private let converter: AVAudioConverter
  private let output: AVAudioFormat
  private var pending: [Float] = []

  init(inputFormat: AVAudioFormat) throws {
    guard
      let output = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(WAV.sampleRate), channels: 1,
        interleaved: false),
      let converter = AVAudioConverter(from: inputFormat, to: output)
    else { throw CaptureError.couldNotStart }
    self.output = output
    self.converter = converter
  }

  nonisolated func tapBlock() -> AVAudioNodeTapBlock {
    { [self] buffer, _ in process(buffer) }
  }

  nonisolated private func process(_ buffer: AVAudioPCMBuffer) {
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate + 32)
    guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
    nonisolated(unsafe) var supplied = false
    var error: NSError?
    converter.convert(to: converted, error: &error) { _, status in
      if supplied {
        status.pointee = .noDataNow
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, converted.frameLength > 0, let channel = converted.floatChannelData?[0] else { return }
    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    lock.withLock { pending.append(contentsOf: samples) }
  }

  nonisolated func drain() -> [Float] {
    lock.withLock {
      defer { pending.removeAll(keepingCapacity: true) }
      return pending
    }
  }
}

/// Generated audio for demos, previews and UI tests: no microphone. Each take follows the
/// next entry of `script` (the last entry repeats), in real time so the screen behaves as
/// with a microphone.
@MainActor
public final class SyntheticCapture: AudioCapture {
  public enum Take: Sendable { case speech, silence, clipped, clap }

  private let script: [Take]
  private var index = 0
  private var current: [Float] = []
  private var produced = 0
  private var started: Date?

  public init(script: [Take] = [.speech]) { self.script = script.isEmpty ? [.speech] : script }

  public func requestPermission() async -> Bool { true }

  public func start() throws {
    current = Self.samples(script[min(index, script.count - 1)])
    index += 1
    produced = 0
    started = Date()
  }

  public func drain() -> [Float] {
    guard let started else { return [] }
    let due = Int(Date().timeIntervalSince(started) * Double(WAV.sampleRate))
    var out: [Float] = []
    while produced < due {
      out.append(produced < current.count ? current[produced] : Self.noise(produced))
      produced += 1
    }
    return out
  }

  public func stop() { started = nil }

  nonisolated private static func noise(_ i: Int) -> Float { Float((i &* 7919) % 200 - 100) / 100_000 }

  /// Synthetic test audio: a harmonic "vowel" tone, silence, a clipped tone, or a clap burst.
  nonisolated public static func samples(_ take: Take) -> [Float] {
    let rate = Float(WAV.sampleRate)
    func tone(seconds: Float, amplitude: Float) -> [Float] {
      let n = Int(seconds * rate)
      return (0..<n).map { i in
        let t = Float(i) / rate
        let envelope = min(1, min(t, seconds - t) / 0.05)
        let v = sin(2 * .pi * 220 * t) + 0.5 * sin(2 * .pi * 440 * t) + 0.25 * sin(2 * .pi * 660 * t)
        return amplitude * envelope * v / 1.75
      }
    }
    let lead = (0..<Int(0.25 * rate)).map(noise)
    switch take {
    case .speech: return lead + tone(seconds: 0.7, amplitude: 0.3)
    case .silence: return (0..<Int(1.5 * rate)).map(noise)
    case .clipped: return lead + tone(seconds: 0.7, amplitude: 3).map { max(-1, min(1, $0)) }
    case .clap:
      return lead + (0..<Int(0.03 * rate)).map { i in Float(((i &* 1_103_515_245 &+ 12345) >> 8) % 2000 - 1000) / 1250 }
    }
  }
}

/// "Hear it": the word in the system voice, on device.
@MainActor
protocol PromptPlayback {
  func say(_ word: String) async
  func stop()
}

@MainActor
final class WordSpeaker: NSObject, PromptPlayback, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()

  private var pending: CheckedContinuation<Void, Never>?
  private var activeUtterance: ObjectIdentifier?

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func say(_ word: String) async {
    stop()
    let utterance = AVSpeechUtterance(string: word)
    utterance.voice = AVSpeechSynthesisVoice.speechVoices()
      .filter { $0.language == "en-US" && !$0.voiceTraits.contains(.isNoveltyVoice) }
      .max { $0.quality.rawValue < $1.quality.rawValue }
      ?? AVSpeechSynthesisVoice(language: "en-US")
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
    await withCheckedContinuation { continuation in
      activeUtterance = ObjectIdentifier(utterance)
      pending = continuation
      synthesizer.speak(utterance)
    }
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    finish(activeUtterance)
  }

  private func finish(_ id: ObjectIdentifier?) {
    guard id == activeUtterance else { return }
    activeUtterance = nil
    pending?.resume()
    pending = nil
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in finish(id) }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in finish(id) }
  }
}
