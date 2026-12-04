import Foundation
import OSLog

/// The app's single source of saved state. Writes the whole document atomically after each
/// change; the data is small (a few hundred attempts a month).
@Observable
final class AppStore {
  private(set) var data: AppData
  private let fileURL: URL?
  private let log = Logger(subsystem: "com.cadence.speechtherapy.app", category: "store")

  /// `fileURL` nil keeps everything in memory (previews and tests).
  init(fileURL: URL?) {
    self.fileURL = fileURL
    if let fileURL, let stored = try? Data(contentsOf: fileURL) {
      do {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        data = try decoder.decode(AppData.self, from: stored)
      } catch {
        // Keep the unreadable file aside rather than overwrite it silently.
        let backup = fileURL.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: fileURL, to: backup)
        data = AppData()
      }
    } else {
      data = AppData()
    }
  }

  static func live() -> AppStore {
    let directory = URL.applicationSupportDirectory.appending(path: "Cadence", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return AppStore(fileURL: directory.appending(path: "cadence.json"))
  }

  static func inMemory(_ data: AppData = AppData()) -> AppStore {
    let store = AppStore(fileURL: nil)
    store.data = data
    return store
  }

  func update(_ change: (inout AppData) -> Void) {
    change(&data)
    save()
  }

  // MARK: Conveniences

  func saveProfile(_ profile: Profile) { update { $0.profile = profile } }

  func record(_ attempt: Attempt) { update { $0.attempts.append(attempt) } }

  func saveCheck(_ check: SoundCheckRecord) { update { $0.checks.append(check) } }

  func setFocus(_ soundIDs: [String]) {
    var seen = Set<String>()
    let unique = soundIDs.filter { seen.insert($0).inserted }
    update { $0.focusSounds = unique }
  }

  func addFocus(_ soundID: String) {
    guard !data.focusSounds.contains(soundID) else { return }
    update { $0.focusSounds.append(soundID) }
  }

  func removeFocus(_ soundID: String) { update { $0.focusSounds.removeAll { $0 == soundID } } }

  func eraseEverything() {
    update { $0 = AppData() }
    RecordingFiles.removeAll()
    if let fileURL { try? FileManager.default.removeItem(at: fileURL.appendingPathExtension("unreadable")) }
  }

  private func save() {
    guard let fileURL else { return }
    do {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.sortedKeys]
      try encoder.encode(data).write(to: fileURL, options: [.atomic, .completeFileProtection])
    } catch {
      log.error("Could not save practice data: \(error.localizedDescription, privacy: .public)")
    }
  }
}
