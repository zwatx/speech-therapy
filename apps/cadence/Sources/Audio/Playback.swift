@preconcurrency import AVFoundation
import Foundation

/// Plays back the child's own recording.
@Observable
final class Playback {
  private(set) var isPlaying = false
  private var player: AVAudioPlayer?
  private var delegate: Delegate?

  func play(_ url: URL) {
    stop()
    try? AVAudioSession.sharedInstance().setCategory(
      .playAndRecord, mode: .default, options: [.defaultToSpeaker])
    try? AVAudioSession.sharedInstance().setActive(true)
    guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
    let delegate = Delegate { [weak self] in self?.isPlaying = false }
    player.delegate = delegate
    self.delegate = delegate
    self.player = player
    isPlaying = player.play()
  }

  func stop() {
    player?.stop()
    player = nil
    delegate = nil
    isPlaying = false
  }

  private final class Delegate: NSObject, AVAudioPlayerDelegate {
    let onFinish: @MainActor () -> Void
    init(onFinish: @escaping @MainActor () -> Void) { self.onFinish = onFinish }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool)
    {
      Task { @MainActor in onFinish() }
    }
  }
}

/// Says a word aloud as an example. A synthesized voice is a stand-in until recorded
/// examples exist; it is labelled "Hear it", never presented as a target to match exactly.
@Observable
final class WordSpeaker {
  private(set) var isSpeaking = false
  private let synthesizer = AVSpeechSynthesizer()
  @ObservationIgnored private var delegate: Delegate?

  init() {
    let delegate = Delegate { [weak self] speaking in self?.isSpeaking = speaking }
    self.delegate = delegate
    synthesizer.delegate = delegate
  }

  func say(_ text: String) {
    try? AVAudioSession.sharedInstance().setCategory(
      .playAndRecord, mode: .default, options: [.defaultToSpeaker])
    try? AVAudioSession.sharedInstance().setActive(true)
    synthesizer.stopSpeaking(at: .immediate)
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
    utterance.rate = 0.42
    utterance.preUtteranceDelay = 0.05
    synthesizer.speak(utterance)
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    isSpeaking = false
  }

  private final class Delegate: NSObject, AVSpeechSynthesizerDelegate {
    let onChange: @MainActor (Bool) -> Void
    init(onChange: @escaping @MainActor (Bool) -> Void) { self.onChange = onChange }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
    ) {
      Task { @MainActor in self.onChange(true) }
    }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
    ) {
      Task { @MainActor in self.onChange(false) }
    }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
    ) {
      Task { @MainActor in self.onChange(false) }
    }
  }
}

#if DEBUG
  /// Writes a short silent WAV instead of using the microphone. UI tests and previews only.
  final class SilentRecorder: Recorder {
    private var url: URL?
    func requestPermission() async -> Bool { true }
    func start(bufferSink: AudioBufferSink?) throws { url = RecordingFiles.newURL() }
    func cancel() { url = nil }
    func live() -> LiveAudio { LiveAudio(level: 0.4) }

    func stop() -> Recording? {
      guard let url else { return nil }
      self.url = nil
      let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
      let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16_000,
        AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
      ]
      guard let file = try? AVAudioFile(forWriting: url, settings: settings),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)
      else { return nil }
      buffer.frameLength = 8_000
      try? file.write(from: buffer)
      return Recording(url: url, duration: 0.5, startTime: nil)
    }
  }

  /// Hands over a fixed WAV instead of recording, so a UI test can drive the real HTTP
  /// service end to end (`-CadenceFixtureAudio <path or bundle resource>`). Debug only.
  final class FixtureRecorder: Recorder {
    private let fixture: URL
    private var started = false

    init(fixture: URL) { self.fixture = fixture }

    /// A file path, or the name of a WAV in the app bundle.
    static func resolve(_ argument: String) -> URL? {
      if FileManager.default.fileExists(atPath: argument) { return URL(filePath: argument) }
      let name = (argument as NSString).deletingPathExtension
      return Bundle.main.url(forResource: name, withExtension: "wav")
    }

    func requestPermission() async -> Bool { true }
    func start(bufferSink: AudioBufferSink?) throws { started = true }
    func cancel() { started = false }
    func live() -> LiveAudio { LiveAudio(level: 0.4) }

    func stop() -> Recording? {
      guard started else { return nil }
      started = false
      let copy = RecordingFiles.newURL()
      guard (try? FileManager.default.copyItem(at: fixture, to: copy)) != nil,
        let file = try? AVAudioFile(forReading: copy)
      else { return nil }
      return Recording(
        url: copy, duration: Double(file.length) / file.fileFormat.sampleRate, startTime: nil)
    }
  }
#endif
