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

/// When each sound starts and ends inside a word's recording (`Resources/Speech/word-sounds.json`).
nonisolated enum WordSounds {
  struct Sound: Sendable { let phone: String; let start: Double; let end: Double }

  private static let table: [String: [Sound]] = {
    guard let url = Bundle.main.url(forResource: "word-sounds", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: [[Any]]]
    else { return [:] }
    return object.mapValues { rows in
      rows.compactMap { row in
        guard row.count == 3, let phone = row[0] as? String,
          let start = (row[1] as? NSNumber)?.doubleValue,
          let end = (row[2] as? NSNumber)?.doubleValue
        else { return nil }
        return Sound(phone: phone, start: start, end: end)
      }
    }
  }()

  static func sounds(for word: String) -> [Sound]? { table[word] }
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
/// Practice words use Cadence's own recorded voice (natural clips rendered from each word's
/// dictionary pronunciation, `scripts/render_speech_clips.py`). Anything else, or a system
/// voice chosen in Settings, uses that voice or the most natural installed English voice.
@Observable
final class WordSpeaker {
  private(set) var isSpeaking = false
  /// What was last asked to be spoken, so a view can tell the practice word from a cue.
  private(set) var spokenText: String?
  private let audio = AudioSessionLease()
  private var current: AVSpeechUtterance?
  private let synthesizer = AVSpeechSynthesizer()
  @ObservationIgnored private var delegate: Delegate?
  @ObservationIgnored private var clip: AVAudioPlayer?
  @ObservationIgnored private var clipDelegate: ClipDelegate?
  @ObservationIgnored private var soundingOut: Task<Void, Never>?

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

  /// Speaks `text` with the chosen voice, or with `voiceIdentifier` for a preview. An empty
  /// identifier is Cadence's voice: a practice word plays its recorded clip.
  func say(_ text: String, voiceIdentifier: String? = nil, slow: Bool = false) {
    synthesizer.stopSpeaking(at: .immediate)
    stopClip()
    guard (try? audio.acquire()) != nil else { return }
    spokenText = text
    let identifier = voiceIdentifier ?? Preferences.voiceIdentifier
    if identifier.isEmpty, let url = Self.clipURL(for: text), playClip(url, slow: slow) { return }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = Self.voice(identifier: identifier)
    utterance.rate = Float(slow ? min(Preferences.speechRate, 0.36) : Preferences.speechRate)
    utterance.pitchMultiplier = 1.0
    utterance.preUtteranceDelay = 0.05
    current = utterance
    synthesizer.speak(utterance)
  }

  func stop() {
    soundingOut?.cancel()
    soundingOut = nil
    synthesizer.stopSpeaking(at: .immediate)
    stopClip()
    current = nil
    audio.release()
    isSpeaking = false
  }

  // MARK: Sounding out

  /// Says a practice word one sound at a time, each when the mouth reaches it (`starts`, in
  /// seconds from now), then the whole word at `blendAt`. The sounds are cut from the word's
  /// own recording at times found offline (`scripts/align_speech_clips.py`). Returns false
  /// when there is no recording or the timings don't match these phones.
  @discardableResult
  func soundOut(_ text: String, phones: [String], starts: [Double], blendAt: Double) -> Bool {
    stop()
    guard Preferences.voiceIdentifier.isEmpty, let url = Self.clipURL(for: text),
      let sounds = WordSounds.sounds(for: text), sounds.map(\.phone) == phones,
      sounds.count == starts.count, let player = try? AVAudioPlayer(contentsOf: url),
      (try? audio.acquire()) != nil
    else { return false }
    player.enableRate = true
    player.rate = 0.75
    player.prepareToPlay()
    spokenText = text
    let rate = Double(player.rate)
    soundingOut = Task { [weak self] in
      let begin = ContinuousClock.now
      // A beat after each shape starts to form, so the sound matches what's on screen.
      for (sound, start) in zip(sounds, starts) {
        try? await Task.sleep(until: begin + .seconds(start + 0.25))
        guard !Task.isCancelled else { return }
        player.currentTime = sound.start
        player.play()
        try? await Task.sleep(for: .seconds(max(sound.end - sound.start, 0.06) / rate))
        player.pause()
      }
      try? await Task.sleep(until: begin + .seconds(blendAt))
      guard !Task.isCancelled, let self else { return }
      self.soundingOut = nil
      // Then the whole word, at the normal pace.
      self.say(text)
    }
    return true
  }

  // MARK: Recorded clips

  /// The bundled clip for a practice word, e.g. "yo-yo" -> word-yo-yo.m4a.
  static func clipURL(for text: String) -> URL? {
    Bundle.main.url(forResource: clipName(for: text), withExtension: "m4a")
  }

  static func clipName(for text: String) -> String {
    let slug = text.lowercased().unicodeScalars.map {
      CharacterSet.alphanumerics.contains($0) && $0.isASCII ? String($0) : "-"
    }.joined()
    let trimmed = slug.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
    return "word-" + trimmed
  }

  private func playClip(_ url: URL, slow: Bool) -> Bool {
    guard let player = try? AVAudioPlayer(contentsOf: url) else { return false }
    let delegate = ClipDelegate { [weak self, weak player] in
      guard let self, let player, self.clip === player else { return }
      self.clip = nil
      self.isSpeaking = false
      self.audio.release()
    }
    player.delegate = delegate
    // Slow / Normal / Fast in Settings, around the recorded pace.
    player.enableRate = true
    let pace = min(max(Preferences.speechRate / 0.45, 0.75), 1.2)
    player.rate = Float(slow ? min(pace, 0.8) : pace)
    clip = player
    clipDelegate = delegate
    guard player.play() else {
      clip = nil
      return false
    }
    isSpeaking = true
    return true
  }

  private func stopClip() {
    guard let clip else { return }
    clip.stop()
    self.clip = nil
    isSpeaking = false
  }

  private final class ClipDelegate: NSObject, AVAudioPlayerDelegate {
    let onFinish: @MainActor () -> Void
    init(onFinish: @escaping @MainActor () -> Void) { self.onFinish = onFinish }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
      Task { @MainActor in self.onFinish() }
    }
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
