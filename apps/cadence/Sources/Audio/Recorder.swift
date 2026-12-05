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
  /// Readies audio while a practice screen is open, so a press starts recording at once.
  func warmUp()
  func coolDown()
}

extension Recorder {
  func warmUp() {}
  func coolDown() {}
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
  /// Held while a practice screen is open, so each press skips activating the session.
  private let standby = AudioSessionLease()
  private let engine = AVAudioEngine()
  private var sink: CaptureSink?
  /// Set while the engine runs ahead of a press (a practice screen is open): a press then
  /// only starts writing, with a short pre-roll, instead of starting the microphone.
  private var router: InputRouter?

  func requestPermission() async -> Bool {
    if AVAudioApplication.shared.recordPermission == .granted { return true }
    return await AVAudioApplication.requestRecordPermission()
  }

  /// Starts the microphone engine while a practice screen is open, so a press records at
  /// once. Nothing is written until a press. Skipped until the family has allowed the
  /// microphone, so this never prompts on its own.
  func warmUp() {
    guard AVAudioApplication.shared.recordPermission == .granted, sink == nil else { return }
    if router != nil, engine.isRunning { return }
    stopWarmEngine()
    guard (try? standby.acquire()) != nil else { return }
    try? AVAudioSession.sharedInstance().setActive(true)
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { return }
    let router = InputRouter(sampleRate: format.sampleRate)
    input.installTap(onBus: 0, bufferSize: 1024, format: format, block: router.tapBlock())
    engine.prepare()
    do {
      try engine.start()
      self.router = router
    } catch {
      input.removeTap(onBus: 0)
    }
  }

  func coolDown() {
    if sink != nil { cancel() }
    stopWarmEngine()
    standby.release()
  }

  /// Stops an engine left running for presses (also after a call or route change stopped it).
  private func stopWarmEngine() {
    guard router != nil else { return }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    router = nil
  }

  func start(bufferSink: AudioBufferSink?) throws {
    cancel()
    // Warm path: the engine is already listening, so just start writing.
    if let router, engine.isRunning {
      let format = engine.inputNode.outputFormat(forBus: 0)
      let sink = try CaptureSink(
        url: RecordingFiles.newURL(), inputFormat: format, bufferSink: bufferSink)
      self.sink = sink
      router.attach(sink)
      return
    }
    stopWarmEngine()
    try audio.acquire()
    // Cheap when already active; brings the session back after a call or Siri ended it.
    try? AVAudioSession.sharedInstance().setActive(true)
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
    if let router {
      // Warm path: stop writing; the engine keeps listening for the next press.
      router.detach()
      self.sink = nil
      return sink.finish()
    }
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

/// Sends input buffers to the recording being written, if any. Between presses it keeps the
/// last quarter second, so a word started just as the finger lands isn't clipped. Runs on the
/// render thread; all mutable state is guarded by `lock`, and buffers are only ever processed
/// on the render thread, in order.
nonisolated final class InputRouter: @unchecked Sendable {
  private let lock = NSLock()
  private var sink: CaptureSink?
  private var preroll: [(AVAudioPCMBuffer, AVAudioTime)] = []
  private var prerollFrames: AVAudioFrameCount = 0
  private var flushPreroll = false
  private let prerollLimit: AVAudioFrameCount

  init(sampleRate: Double) { prerollLimit = AVAudioFrameCount(sampleRate * 0.25) }

  func tapBlock() -> AVAudioNodeTapBlock {
    { [self] buffer, time in route(buffer, at: time) }
  }

  func attach(_ sink: CaptureSink) {
    lock.withLock {
      self.sink = sink
      flushPreroll = true
    }
  }

  func detach() {
    lock.withLock { sink = nil }
  }

  private func route(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
    let (target, pending): (CaptureSink?, [(AVAudioPCMBuffer, AVAudioTime)]) = lock.withLock {
      if let sink {
        let pending = flushPreroll ? preroll : []
        if flushPreroll {
          preroll = []
          prerollFrames = 0
          flushPreroll = false
        }
        return (sink, pending)
      }
      // Tap buffers are reused, so keep a copy.
      if let copy = Self.copy(buffer) {
        preroll.append((copy, time))
        prerollFrames += copy.frameLength
        while let first = preroll.first, prerollFrames - first.0.frameLength >= prerollLimit {
          prerollFrames -= first.0.frameLength
          preroll.removeFirst()
        }
      }
      return (nil, [])
    }
    guard let target else { return }
    for (old, oldTime) in pending { target.process(old, at: oldTime) }
    target.process(buffer, at: time)
  }

  private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
      let source = buffer.floatChannelData, let target = copy.floatChannelData
    else { return nil }
    copy.frameLength = buffer.frameLength
    let bytes = Int(buffer.frameLength) * MemoryLayout<Float>.size * Int(buffer.stride)
    for channel in 0..<Int(buffer.format.channelCount) {
      memcpy(target[channel], source[channel], bytes)
    }
    return copy
  }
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
