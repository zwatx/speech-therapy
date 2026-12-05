import Foundation

/// Device settings kept in UserDefaults (not practice data, so Erase leaves them alone).
nonisolated enum Preferences {
  /// Hold the microphone to talk (default), or tap to start and stop.
  static let holdToTalkKey = "cadence.holdToTalk"
  /// The chosen example voice's identifier; empty picks the best installed voice.
  static let voiceKey = "cadence.voiceIdentifier"
  /// AVSpeechUtterance rate for examples.
  static let speechRateKey = "cadence.speechRate"
  /// Say each result out loud after a try, for children still learning to read.
  static let speakResultsKey = "cadence.speakResults"

  static let defaultSpeechRate = 0.45

  static var holdToTalk: Bool {
    UserDefaults.standard.object(forKey: holdToTalkKey) as? Bool ?? true
  }

  static var voiceIdentifier: String {
    UserDefaults.standard.string(forKey: voiceKey) ?? ""
  }

  static var speechRate: Double {
    UserDefaults.standard.object(forKey: speechRateKey) as? Double ?? defaultSpeechRate
  }

  static var speakResults: Bool {
    UserDefaults.standard.bool(forKey: speakResultsKey)
  }
}
