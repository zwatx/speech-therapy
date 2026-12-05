import Foundation

/// Pilot visits on this device. Everything lives under one folder that is excluded from
/// iCloud and computer backups, and every file is written with data protection, so a visit
/// leaves the phone only when the adult exports it.
///
///     <root>/visits/<folder>/visit.json      the visit, resumable
///     <root>/visits/<folder>/audio/<id>.wav
///     <root>/exports/<folder>/…               the bundle being shared
///     <root>/exports/<folder>.zip
public final class PilotStore: Sendable {
  public let root: URL

  public enum StoreError: Error, Equatable, CustomStringConvertible {
    case visitExists(String)
    case missingAudio(String)

    public var description: String {
      switch self {
      case .visitExists: "This child already has this visit on the phone. Resume it from the start screen, or delete it first."
      case .missingAudio(let f): "A recording is missing: \(f)."
      }
    }
  }

  /// Application Support/CadencePilot.
  public static var defaultRoot: URL {
    URL.applicationSupportDirectory.appending(path: "CadencePilot", directoryHint: .isDirectory)
  }

  public init(root: URL = PilotStore.defaultRoot) throws {
    self.root = root
    try prepare(root)
    try prepare(visitsDirectory)
    try prepare(exportsDirectory)
    try reconcile()
  }

  var visitsDirectory: URL { root.appending(path: "visits", directoryHint: .isDirectory) }
  var exportsDirectory: URL { root.appending(path: "exports", directoryHint: .isDirectory) }

  public func directory(for id: String) -> URL {
    visitsDirectory.appending(path: id, directoryHint: .isDirectory)
  }

  public func audioURL(visit id: String, file: String) -> URL {
    directory(for: id).appending(path: file)
  }

  // MARK: Protection

  private func prepare(_ directory: URL) throws {
    var attributes: [FileAttributeKey: Any] = [:]
    #if os(iOS)
      attributes[.protectionKey] = FileProtectionType.completeUnlessOpen
    #endif
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
    var url = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
  }

  private func write(_ data: Data, to url: URL) throws {
    var options: Data.WritingOptions = [.atomic]
    #if os(iOS)
      options.insert(.completeFileProtectionUnlessOpen)
    #endif
    try data.write(to: url, options: options)
  }

  // MARK: Visits

  /// Creates the visit's folder. Refuses a second copy of the same child and visit number.
  public func create(_ record: VisitRecord) throws {
    let m = record.manifest
    if try visits().contains(where: { $0.manifest.participantCode == m.participantCode && $0.manifest.visit == m.visit }) {
      throw StoreError.visitExists(record.id)
    }
    try prepare(directory(for: record.id))
    try prepare(directory(for: record.id).appending(path: "audio", directoryHint: .isDirectory))
    try save(record)
  }

  public func save(_ record: VisitRecord) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try write(try encoder.encode(record), to: directory(for: record.id).appending(path: "visit.json"))
  }

  public func visits() throws -> [VisitRecord] {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let folders = try FileManager.default.contentsOfDirectory(at: visitsDirectory, includingPropertiesForKeys: nil)
    return try folders.map { folder in
      var visit = try decoder.decode(VisitRecord.self, from: Data(contentsOf: folder.appending(path: "visit.json")))
      // Older releases only updated completion on Next.
      for step in visit.steps {
        if let block = visit.block(step), block.status != .complete,
          block.attempts.filter({ $0.status == .recorded }).count == VisitRecord.tries(for: block.kind) {
          switch step {
          case .practice(let i): visit.manifest.blocks[i].status = .complete
          case .anchor(let i): visit.manifest.anchors[i].status = .complete
          case .guardTrial: break
          }
        }
      }
      return visit
    }.sorted { $0.createdAt > $1.createdAt }
  }

  private func removeIfPresent(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) }
    catch let error as CocoaError where error.code == .fileNoSuchFile {}
  }

  private func contents(_ url: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
  }

  private func reconcile() throws {
    for marker in try contents(root) where marker.lastPathComponent.hasPrefix("deleting-cadence-pilot-") {
      try finishDeletion(String(marker.lastPathComponent.dropFirst("deleting-".count)))
    }
    for folder in try contents(visitsDirectory) {
      // A crash during creation or legacy deletion can leave a folder without its index.
      if try !contents(folder).contains(where: { $0.lastPathComponent == "visit.json" }) {
        try delete(folder.lastPathComponent)
      }
    }
    let saved = try visits()
    let ids = Set(saved.map(\.id))
    for export in try contents(exportsDirectory) {
      let id = export.pathExtension == "zip" ? export.deletingPathExtension().lastPathComponent : export.lastPathComponent
      if !ids.contains(id) { try removeIfPresent(export) }
    }
    for visit in saved {
      let audio = directory(for: visit.id).appending(path: "audio")
      let referenced = Set(visit.audioFiles)
      for file in try contents(audio) where !referenced.contains("audio/" + file.lastPathComponent) {
        try removeIfPresent(file)
      }
    }
  }

  /// Saves a take as 16 kHz mono PCM16 under the visit's `audio/` folder.
  public func writeTake(_ samples: [Float], visit id: String, file: String) throws {
    let url = audioURL(visit: id, file: file)
    var options: Data.WritingOptions = [.withoutOverwriting]
    #if os(iOS)
      options.insert(.completeFileProtectionUnlessOpen)
    #endif
    try WAV.encode(samples).write(to: url, options: options)
  }

  public func removeFile(visit id: String, file: String) {
    try? FileManager.default.removeItem(at: audioURL(visit: id, file: file))
  }

  /// Deletes the visit, its audio and any export of it.
  public func delete(_ id: String) throws {
    try write(Data(), to: root.appending(path: "deleting-" + id))
    try finishDeletion(id)
  }

  private func finishDeletion(_ id: String) throws {
    try removeIfPresent(exportsDirectory.appending(path: id + ".zip"))
    try removeIfPresent(exportsDirectory.appending(path: id))
    try removeIfPresent(directory(for: id))
    try removeIfPresent(root.appending(path: "deleting-" + id))
  }

  func commitTake(_ samples: [Float], record: VisitRecord, file: String) throws {
    try writeTake(samples, visit: record.id, file: file)
    do { try save(record) }
    catch {
      try removeIfPresent(audioURL(visit: record.id, file: file))
      throw error
    }
  }

  // MARK: Export

  /// Writes the `cadence-pilot-export/1` bundle folder and its zip. Returns both.
  /// Unusable takes are exported too; only skipped tries have no audio.
  public func export(_ record: VisitRecord) throws -> (folder: URL, zip: URL) {
    let name = record.manifest.folderName
    let folder = exportsDirectory.appending(path: name, directoryHint: .isDirectory)
    let zip = exportsDirectory.appending(path: name + ".zip")
    try removeIfPresent(folder)
    try removeIfPresent(zip)
    try prepare(folder)
    try prepare(folder.appending(path: "audio", directoryHint: .isDirectory))

    let manifest = try record.manifest.encoded()
    try write(manifest, to: folder.appending(path: "manifest.json"))
    var entries = [
      StoredZip.Entry(path: name + "/", data: nil),
      StoredZip.Entry(path: name + "/manifest.json", data: manifest),
      StoredZip.Entry(path: name + "/audio/", data: nil),
    ]
    for file in record.audioFiles {
      let source = audioURL(visit: record.id, file: file)
      guard let data = try? Data(contentsOf: source) else { throw StoreError.missingAudio(file) }
      try write(data, to: folder.appending(path: file))
      entries.append(StoredZip.Entry(path: name + "/" + file, data: data))
    }
    try write(StoredZip.archive(entries, modified: record.createdAt), to: zip)
    return (folder, zip)
  }
}
