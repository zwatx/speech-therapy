@preconcurrency import AVFoundation
import Foundation

/// All audio operations use the same category. Only the final owner deactivates it.
final class AudioSessionLease {
  private static var owners = 0
  private var active = false

  func acquire() throws {
    guard !active else { return }
    if Self.owners == 0 {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true)
    }
    Self.owners += 1
    active = true
  }

  func release() {
    guard active else { return }
    active = false
    Self.owners -= 1
    if Self.owners == 0 {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
  }
}

/// Plays back the child's own recording.
@Observable
final class Playback {
  private(set) var isPlaying = false
  private let audio = AudioSessionLease()
  private var player: AVAudioPlayer?
  private var delegate: Delegate?

  func play(_ url: URL) {
    stop()
    guard let player = try? AVAudioPlayer(contentsOf: url),
      (try? audio.acquire()) != nil else { return }
    let delegate = Delegate { [weak self, weak player] in
      guard let self, self.player === player else { return }
      self.stop()
    }
    player.delegate = delegate
    self.delegate = delegate
    self.player = player
    isPlaying = player.play()
    if !isPlaying { stop() }
  }

  func stop() {
    player?.stop()
    audio.release()
    player = nil
    delegate = nil
    isPlaying = false
  }

  private final class Delegate: NSObject, AVAudioPlayerDelegate {
    let onFinish: @MainActor () -> Void
    init(onFinish: @escaping @MainActor () -> Void) { self.onFinish = onFinish }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
      Task { @MainActor in onFinish() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool)
    {
      Task { @MainActor in onFinish() }
    }
  }
}

/// Says a word aloud as an example. A synthesized voice is a stand-in until recorded
/// examples exist; it is labelled "Hear it", never presented as a target to match exactly.
/// Uses the voice chosen in Settings, or the most natural installed English voice
/// (Premium, then Enhanced).
@Observable
final class WordSpeaker {
  private(set) var isSpeaking = false
  /// What was last asked to be spoken, so a view can tell the practice word from a cue.
  private(set) var spokenText: String?
  private let audio = AudioSessionLease()
  private var current: AVSpeechUtterance?
  private let synthesizer = AVSpeechSynthesizer()
  @ObservationIgnored private var delegate: Delegate?

  init() {
    let delegate = Delegate { [weak self] speaking, utterance in
      guard let self, self.current.map(ObjectIdentifier.init) == utterance else { return }
      self.isSpeaking = speaking
      if !speaking {
        self.current = nil
        self.audio.release()
      }
    }
    self.delegate = delegate
    synthesizer.delegate = delegate
  }

  /// Speaks `text` with the chosen voice, or with `voiceIdentifier` for a preview.
  func say(_ text: String, voiceIdentifier: String? = nil) {
    synthesizer.stopSpeaking(at: .immediate)
    guard (try? audio.acquire()) != nil else { return }
    spokenText = text
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = Self.voice(identifier: voiceIdentifier ?? Preferences.voiceIdentifier)
    utterance.rate = Float(Preferences.speechRate)
    utterance.pitchMultiplier = 1.0
    utterance.preUtteranceDelay = 0.05
    current = utterance
    synthesizer.speak(utterance)
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    current = nil
    audio.release()
    isSpeaking = false
  }

  /// The chosen voice if it is still installed, else the best English voice.
  static func voice(identifier: String) -> AVSpeechSynthesisVoice? {
    if !identifier.isEmpty, let chosen = AVSpeechSynthesisVoice(identifier: identifier) {
      return chosen
    }
    return bestVoice() ?? AVSpeechSynthesisVoice(language: "en-US")
  }

  /// English voices worth offering: no novelty voices, best quality first, US English first.
  static func englishVoices() -> [AVSpeechSynthesisVoice] {
    AVSpeechSynthesisVoice.speechVoices()
      .filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
      .sorted { rank($0) > rank($1) }
  }

  static func bestVoice() -> AVSpeechSynthesisVoice? {
    englishVoices().first { !$0.voiceTraits.contains(.isPersonalVoice) }
  }

  private static func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
    var score = voice.quality.rawValue * 100
    if voice.language == "en-US" { score += 20 }
    // Clear, warm voices that read well to children.
    let favorites = ["Ava", "Zoe", "Evan", "Nathan", "Samantha", "Allison", "Susan", "Tom"]
    if favorites.contains(where: { voice.name.hasPrefix($0) }) { score += 10 }
    return score
  }

  private final class Delegate: NSObject, AVSpeechSynthesizerDelegate {
    let onChange: @MainActor (Bool, ObjectIdentifier) -> Void
    init(onChange: @escaping @MainActor (Bool, ObjectIdentifier) -> Void) { self.onChange = onChange }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance
    ) {
      let id = ObjectIdentifier(utterance)
      Task { @MainActor in self.onChange(true, id) }
    }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
    ) {
      let id = ObjectIdentifier(utterance)
      Task { @MainActor in self.onChange(false, id) }
    }

    nonisolated func speechSynthesizer(
      _ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance
    ) {
      let id = ObjectIdentifier(utterance)
      Task { @MainActor in self.onChange(false, id) }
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
