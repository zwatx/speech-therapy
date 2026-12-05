import XCTest

@testable import CadencePilotKit

final class StoreTests: XCTestCase {
  func testEverythingIsExcludedFromBackup() throws {
    let root = try Support.tempDir().appending(path: "CadencePilot")
    let store = try PilotStore(root: root)
    let record = Support.record(try PilotWordList.bundledSample())
    try store.create(record)
    for url in [root, store.visitsDirectory, store.exportsDirectory, store.directory(for: record.id), store.directory(for: record.id).appending(path: "audio")] {
      let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
      XCTAssertEqual(values.isExcludedFromBackup, true, url.path)
    }
    let (folder, _) = try store.export(record)
    XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    #if os(iOS)
      let attributes = try FileManager.default.attributesOfItem(atPath: store.directory(for: record.id).appending(path: "visit.json").path)
      XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .completeUnlessOpen)
    #endif
  }

  func testRecoveryCleansUncommittedTakeAndInterruptedDeletion() throws {
    let root = try Support.tempDir()
    let store = try PilotStore(root: root)
    var visit = Support.record(try PilotWordList.bundledSample())
    try store.create(visit)
    let saved = "audio/" + visit.nextTakeID! + ".wav"
    visit.addTake(durationS: 1, usable: true)
    try store.commitTake([0.1], record: visit, file: saved)
    let original = try Data(contentsOf: store.audioURL(visit: visit.id, file: saved))
    XCTAssertThrowsError(try store.writeTake([0.2], visit: visit.id, file: saved))
    XCTAssertEqual(try Data(contentsOf: store.audioURL(visit: visit.id, file: saved)), original)
    let orphan = "audio/" + visit.nextTakeID! + ".wav"
    try store.writeTake([0.2], visit: visit.id, file: orphan)
    let recovered = try PilotStore(root: root)
    XCTAssertEqual(try recovered.visits(), [visit])
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(visit: visit.id, file: orphan).path))
    let exported = try store.export(visit)
    try Data().write(to: root.appending(path: "deleting-" + visit.id))
    try FileManager.default.removeItem(at: exported.zip)
    XCTAssertTrue(try PilotStore(root: root).visits().isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: exported.folder.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: visit.id).path))

    // Legacy deletion removed the visit before either export.
    try FileManager.default.createDirectory(at: exported.folder, withIntermediateDirectories: false)
    try original.write(to: exported.folder.appending(path: "take.wav"))
    try original.write(to: exported.zip)
    _ = try PilotStore(root: root)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.exportsDirectory.path).isEmpty)
  }

  func testFailedManifestWriteRollsBackTake() throws {
    let store = try PilotStore(root: Support.tempDir())
    var visit = Support.record(try PilotWordList.bundledSample())
    try store.create(visit)
    let index = store.directory(for: visit.id).appending(path: "visit.json")
    let committed = try Data(contentsOf: index)
    try FileManager.default.removeItem(at: index)
    try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
    let file = "audio/" + visit.nextTakeID! + ".wav"
    visit.addTake(durationS: 1, usable: true)
    XCTAssertThrowsError(try store.commitTake([0.1], record: visit, file: file))
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(visit: visit.id, file: file).path))
    try FileManager.default.removeItem(at: index)
    try committed.write(to: index)
    XCTAssertTrue(try XCTUnwrap(store.visits().first).audioFiles.isEmpty)
  }

  func testSaveResumeAndDelete() throws {
    let store = try PilotStore(root: try Support.tempDir())
    var record = Support.record(try PilotWordList.bundledSample())
    try store.create(record)
    let id = try XCTUnwrap(record.nextTakeID)
    try store.writeTake(SyntheticCapture.samples(.speech), visit: record.id, file: "audio/\(id).wav")
    record.addTake(durationS: 0.95, usable: true)
    try store.save(record)

    let resumed = try XCTUnwrap(try store.visits().first)
    XCTAssertEqual(resumed, record)
    XCTAssertEqual(resumed.nextTakeID, "P-7F3K-v1-B1-a2")

    XCTAssertThrowsError(try store.create(Support.record(try PilotWordList.bundledSample()))) {
      XCTAssertEqual($0 as? PilotStore.StoreError, .visitExists(record.id))
    }

    _ = try store.export(record)
    try store.delete(record.id)
    XCTAssertTrue(try store.visits().isEmpty)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.exportsDirectory.path).isEmpty)
  }
}

final class AudioCheckTests: XCTestCase {
  func testTakeQuality() {
    XCTAssertEqual(AudioChecks.takeQuality(SyntheticCapture.samples(.speech)), .usable)
    XCTAssertEqual(AudioChecks.takeQuality(SyntheticCapture.samples(.silence)), .tooQuiet)
    XCTAssertEqual(AudioChecks.takeQuality(SyntheticCapture.samples(.clipped)), .clipped)
    XCTAssertEqual(AudioChecks.takeQuality([]), .tooQuiet)
  }

  func testMicLevel() {
    XCTAssertEqual(AudioChecks.micLevel(SyntheticCapture.samples(.speech)), .ok)
    XCTAssertEqual(AudioChecks.micLevel(SyntheticCapture.samples(.silence)), .tooQuiet)
    XCTAssertEqual(AudioChecks.micLevel(SyntheticCapture.samples(.clipped)), .tooLoud)
  }

  func testEndpointerStopsAfterPauseOrLimit() {
    func run(_ mode: Endpointer.Mode, _ frames: [Float]) -> Double? {
      var e = Endpointer(mode)
      for db in frames where e.feed(frameDB: db) { return e.elapsed }
      return nil
    }
    let speech = Array(repeating: Float(-20), count: 30)
    let silence = Array(repeating: Float(-70), count: 400)
    // 0.6 s of sound, then stops after 0.8 s of silence.
    XCTAssertEqual(run(Endpointer.speech, speech + silence)!, 1.4, accuracy: 0.001)
    // Silence alone runs to the 5 s limit.
    XCTAssertEqual(run(Endpointer.speech, silence)!, 5, accuracy: 0.001)
    XCTAssertEqual(run(Endpointer.quietRoom, silence)!, 2, accuracy: 0.001)
    XCTAssertNil(run(Endpointer.speech, Array(repeating: -20, count: 100)))
  }

  @MainActor
  func testRecorderEndpointsSyntheticTake() async throws {
    let recorder = TakeRecorder(capture: SyntheticCapture(script: [.speech]))
    let samples = try await recorder.record(Endpointer.speech)
    let seconds = Double(samples.count) / 16_000
    XCTAssertGreaterThan(seconds, 1.6)  // 0.25 s lead + 0.7 s tone + 0.8 s pause, to the frame
    XCTAssertLessThan(seconds, 1.9)
    XCTAssertEqual(AudioChecks.takeQuality(samples), .usable)
    XCTAssertFalse(recorder.isRecording)
  }
}

final class NoNetworkTests: XCTestCase {
  /// The kit must never talk to a network or touch a camera. Scan its sources for the APIs
  /// that could.
  func testSourcesUseNoNetworkOrCameraAPIs() throws {
    let sources = Support.packageRoot.appending(path: "Sources")
    let forbidden = [
      "URLSession", "URLRequest", "NWConnection", "NWPathMonitor", "NWListener", "import Network",
      "CFSocket", "CFStream", "Socket(", "WKWebView", "import WebKit", "SFSafariViewController",
      "MultipeerConnectivity", "CloudKit", "CKContainer", "http://", "https://", "openURL", ".open(",
      "AVCaptureDevice", "AVCaptureSession", "ARSession", "import Vision", "NSURLConnection",
      "UIImagePickerController",
    ]
    var scanned = 0
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
    for case let url as URL in files where ["swift", "json"].contains(url.pathExtension) {
      let text = try String(contentsOf: url, encoding: .utf8)
      scanned += 1
      for symbol in forbidden {
        XCTAssertFalse(text.contains(symbol), "\(url.lastPathComponent) uses \(symbol)")
      }
    }
    XCTAssertGreaterThan(scanned, 10)
  }
}
