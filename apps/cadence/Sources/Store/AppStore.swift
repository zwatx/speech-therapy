import Foundation
import OSLog

/// The app's single source of saved state. Writes the whole document atomically after each
/// change; the data is small (a few hundred attempts a month).
@Observable
final class AppStore {
  private(set) var data: AppData
  /// The latest save failed (usually a full iPhone). Practice screens show a small notice.
  private(set) var saveFailed = false
  /// Saved practice couldn't be read at launch and was set aside; shown once.
  private(set) var foundUnreadableData = false
  private let fileURL: URL?
  private let dataDirectory: URL?
  private let log = Logger(subsystem: "com.cadence.speechtherapy.app", category: "store")

  /// `fileURL` nil keeps everything in memory (previews and tests).
  init(fileURL: URL?, dataDirectory: URL? = nil) {
    self.fileURL = fileURL
    self.dataDirectory = dataDirectory
    if let dataDirectory {
      do {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Self.excludeFromBackup(dataDirectory)
        for url in try FileManager.default.contentsOfDirectory(at: dataDirectory, includingPropertiesForKeys: nil) {
          try Self.excludeFromBackup(url)
        }
      } catch {
        log.error("Could not protect practice data: \(error.localizedDescription)")
      }
    }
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
        // A child's practice history never goes to iCloud or computer backups.
        if dataDirectory != nil, FileManager.default.fileExists(atPath: backup.path()) {
          do { try Self.excludeFromBackup(backup) } catch {
            log.error("Could not protect unreadable practice data: \(error.localizedDescription)")
          }
        }
        data = AppData()
        foundUnreadableData = true
      }
    } else {
      data = AppData()
    }
  }

  static func live() -> AppStore {
    let directory = URL.applicationSupportDirectory.appending(path: "Cadence", directoryHint: .isDirectory)
    return AppStore(fileURL: directory.appending(path: "cadence.json"), dataDirectory: directory)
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

  /// Removes saved practice, any recordings, and the feedback-service address.
  func eraseEverything(
    recordings: URL = RecordingFiles.directory, defaults: UserDefaults = .standard
  ) throws {
    try RecordingFiles.removeIfPresent(recordings)
    if let dataDirectory {
      try RecordingFiles.removeIfPresent(dataDirectory)
    } else if let fileURL {
      try RecordingFiles.removeIfPresent(fileURL.appendingPathExtension("unreadable"))
      try RecordingFiles.removeIfPresent(fileURL)
    }
    AnalysisEndpoint.setBaseURL(nil, in: defaults)
    data = AppData()
    saveFailed = false
    foundUnreadableData = false
  }

  /// The one-time notice about unreadable saved practice has been seen.
  func acknowledgeUnreadableData() { foundUnreadableData = false }

  private static func excludeFromBackup(_ url: URL) throws {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try target.setResourceValues(values)
    target.removeAllCachedResourceValues()
    guard try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    else { throw CocoaError(.fileWriteUnknown) }
  }

  private func save() {
    guard let fileURL else { return }
    do {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.sortedKeys]
      if let dataDirectory {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Self.excludeFromBackup(dataDirectory)
      }
      try encoder.encode(data).write(to: fileURL, options: [.atomic, .completeFileProtection])
      if dataDirectory != nil { try Self.excludeFromBackup(fileURL) }
      saveFailed = false
    } catch {
      saveFailed = true
      log.error("Could not save practice data: \(error.localizedDescription, privacy: .public)")
    }
  }
}
