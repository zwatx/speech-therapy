@preconcurrency import AVFoundation
import Foundation

/// A finished recording: a 16 kHz mono PCM16 WAV in the temporary directory.
nonisolated struct Recording: Equatable, Sendable {
  let url: URL
  let duration: TimeInterval
  /// Host-clock time (seconds, same clock as ARFrame.timestamp) of the first sample.
  let startTime: TimeInterval?
}

/// What the screen can show while recording.
nonisolated struct LiveAudio: Sendable {
  /// 0…1, roughly perceptual.
  let level: Float
}

/// Receives each native-rate input buffer on the audio render thread (for the live guide).
typealias AudioBufferSink = @Sendable (AVAudioPCMBuffer) -> Void

protocol Recorder: AnyObject {
  func requestPermission() async -> Bool
  /// Starts recording. `bufferSink`, if given, also receives every native-rate input buffer.
  func start(bufferSink: AudioBufferSink?) throws
  /// Stops and returns the recording, or nil when nothing was captured.
  func stop() -> Recording?
  func cancel()
  func live() -> LiveAudio
}

enum RecorderError: Error {
  case noInput
  case couldNotStart
}

nonisolated enum RecordingFiles {
  static let directory = URL.temporaryDirectory.appending(path: "attempts", directoryHint: .isDirectory)

  static func newURL() -> URL {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appending(path: "\(UUID().uuidString).wav")
  }

  /// Attempts are kept only while they can be replayed; clear them when a session ends.
  static func removeIfPresent(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) }
    catch let error as CocoaError where error.code == .fileNoSuchFile { }
  }

  static func removeAll() {
    try? FileManager.default.removeItem(at: directory)
  }
}

/// Microphone capture through AVAudioEngine: converts the input to 16 kHz mono, writes a
/// PCM16 WAV, and keeps a short ring of samples for the live display.
final class MicrophoneRecorder: Recorder {
  nonisolated static let sampleRate: Double = 16_000
  /// Hard stop so a forgotten recording can't run on.
  nonisolated static let maxDuration: TimeInterval = 5

  private let audio = AudioSessionLease()
  private let engine = AVAudioEngine()
  private var sink: CaptureSink?

  func requestPermission() async -> Bool {
    await AVAudioApplication.requestRecordPermission()
  }

  func start(bufferSink: AudioBufferSink?) throws {
    cancel()
    try audio.acquire()
    var started = false
    defer { if !started { audio.release() } }

    let input = engine.inputNode
    let inputFormat = input.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      throw RecorderError.noInput
    }
    let sink = try CaptureSink(
      url: RecordingFiles.newURL(), inputFormat: inputFormat, bufferSink: bufferSink)
    self.sink = sink
    // The tap block must not inherit main-actor isolation: it runs on the render thread.
    input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: sink.tapBlock())
    engine.prepare()
    do {
      try engine.start()
      started = true
    } catch {
      input.removeTap(onBus: 0)
      if let recording = sink.finish() { try? FileManager.default.removeItem(at: recording.url) }
      self.sink = nil
      throw RecorderError.couldNotStart
    }
  }

  func stop() -> Recording? {
    guard let sink else { return nil }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    audio.release()
    self.sink = nil
    return sink.finish()
  }

  func cancel() {
    if let recording = stop() { try? FileManager.default.removeItem(at: recording.url) }
  }

  func live() -> LiveAudio { sink?.live() ?? LiveAudio(level: 0) }
}

/// Runs on the audio render thread. All mutable state is guarded by `lock`.
nonisolated final class CaptureSink: @unchecked Sendable {
  private let lock = NSLock()
  private let url: URL
  private var file: AVAudioFile?
  private let converter: AVAudioConverter
  private let outputFormat: AVAudioFormat
  private var writeFailed = false
  private var frames: AVAudioFramePosition = 0
  private var startTime: TimeInterval?
  private var level: Float = 0
  private let bufferSink: AudioBufferSink?

  init(url: URL, inputFormat: AVAudioFormat, bufferSink: AudioBufferSink?) throws {
    self.url = url
    self.bufferSink = bufferSink
    guard
      let output = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: MicrophoneRecorder.sampleRate,
        channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: inputFormat, to: output)
    else { throw RecorderError.couldNotStart }
    outputFormat = output
    self.converter = converter
    let settings: [String: Any] = [
      AVFormatIDKey: Int(kAudioFormatLinearPCM),
      AVSampleRateKey: MicrophoneRecorder.sampleRate,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
    ]
    file = try AVAudioFile(
      forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
  }

  func tapBlock() -> AVAudioNodeTapBlock {
    { [self] buffer, time in process(buffer, at: time) }
  }

  func process(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
    // The live guide prefers the native rate, so it sees the buffer before conversion.
    bufferSink?(buffer)
    let ratio = outputFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
    guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity)
    else { return }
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
    guard error == nil, converted.frameLength > 0, let channel = converted.floatChannelData?[0]
    else { return }
    let count = Int(converted.frameLength)
    var sum: Float = 0
    for s in UnsafeBufferPointer(start: channel, count: count) { sum += s * s }
    let rms = (sum / Float(count)).squareRoot()
    // Map roughly -60…0 dBFS onto 0…1.
    let db = 20 * log10(max(rms, 1e-6))
    let normalized = min(max((db + 60) / 60, 0), 1)

    lock.withLock {
      guard let file else { return }
      if startTime == nil, time.isHostTimeValid {
        startTime = AVAudioTime.seconds(forHostTime: time.hostTime)
      }
      do { try file.write(from: converted) } catch {
        writeFailed = true
        self.file = nil
        return
      }
      frames += AVAudioFramePosition(count)
      level = max(normalized, level * 0.6)
      if Double(frames) / MicrophoneRecorder.sampleRate >= MicrophoneRecorder.maxDuration {
        self.file = nil
      }
    }
  }

  func live() -> LiveAudio {
    lock.withLock { LiveAudio(level: level) }
  }

  func finish() -> Recording? {
    lock.withLock {
      file = nil  // closes the file
      guard !writeFailed, frames > 0 else {
        try? FileManager.default.removeItem(at: url)
        return nil
      }
      return Recording(
        url: url, duration: Double(frames) / MicrophoneRecorder.sampleRate, startTime: startTime)
    }
  }
}
