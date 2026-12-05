import XCTest

@testable import CadencePilotKit

/// A whole fake visit with synthetic audio, through the store and export, checked by an
/// independent validator written here and by the protocol team's `pilot_schema.py`.
final class EndToEndTests: XCTestCase {
  func testWholeVisitExportsAValidBundle() throws {
    let list = try XCTUnwrap(Support.realWordList())
    let root = try Support.tempDir()
    let store = try PilotStore(root: root)
    for visit in 1...2 {
      var record = Support.record(list, Support.setup(visit: visit))
      record.manifest.appBuild = "synthetic"
      try store.create(record)

      func take(_ kind: SyntheticCapture.Take, nonspeech: Bool = false) throws {
        let samples = SyntheticCapture.samples(kind)
        let id = try XCTUnwrap(record.nextTakeID)
        let usable = nonspeech || AudioChecks.takeQuality(samples) == .usable
        record.addTake(durationS: Double(samples.count) / 16_000, usable: usable)
        try store.commitTake(samples, record: record, file: "audio/\(id).wav")
      }

      // B1: one silent take is re-asked, then four usable tries.
      try take(.silence)
      for _ in 0..<4 { try take(.speech) }
      record.advance()
      // B2: one clipped take, one skipped try.
      try take(.clipped)
      try take(.speech); record.skip(); try take(.speech); try take(.speech)
      record.advance()
      // B3: complete.
      for _ in 0..<4 { try take(.speech) }
      record.advance()
      // B4: one try, then the child doesn't want the word.
      try take(.speech)
      record.refuseBlock()
      record.advance() // Child wants to continue.
      // G1 is retained even though it was quiet.
      try take(.silence)
      record.advance()
      try take(.speech)
      record.advance()
      try take(.silence, nonspeech: true)
      record.advance()
      record.skip()
      // Anchors: three recorded, then the adult ends the visit.
      for _ in 0..<3 {
        try take(.speech)
        record.advance()
      }
      record.endEarly()
      record.manifest.notes = "synthetic test visit"
      try store.save(record)

      let (folder, zip) = try store.export(record)
      XCTAssertEqual(folder.lastPathComponent, "cadence-pilot-P-7F3K-v\(visit)-20261210")

      // Statuses as expected.
      let m = try JSONDecoder().decode(ExportManifest.self, from: Data(contentsOf: folder.appending(path: "manifest.json")))
      XCTAssertEqual(m.blocks.map(\.status), [.complete, .incomplete, .complete, .refused])
      XCTAssertEqual(m.blocks[0].attempts.map(\.status), [.retryUnusable, .recorded, .recorded, .recorded, .recorded])
      XCTAssertEqual(m.blocks[1].attempts.map(\.status), [.retryUnusable, .recorded, .skipped, .recorded, .recorded])
      XCTAssertEqual(m.guards.map(\.status), [.retryUnusable, .recorded, .recorded, .skipped])
      XCTAssertEqual(m.anchors.map(\.status), [.complete, .complete, .complete, .incomplete])

      try SchemaValidator.validate(folder: folder)
      try runPythonValidator(folder.appending(path: "manifest.json"))
      try checkZip(zip, matches: folder)
    }
    try runPython(["-m", "cadence_model.pilot_plan", "--rehearsal", store.exportsDirectory.path, root.appending(path: "plan.json").path])
  }

  func testRefusalExportIsValidAndHasNoAudio() throws {
    let store = try PilotStore(root: try Support.tempDir())
    var record = Support.record(try XCTUnwrap(Support.realWordList()), Support.setup("P-ABCD", visit: 2))
    record.recordAssentRefused()
    try store.create(record)
    let (folder, _) = try store.export(record)
    try SchemaValidator.validate(folder: folder)
    try runPythonValidator(folder.appending(path: "manifest.json"))
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "audio").path).isEmpty)
  }

  // MARK: Helpers

  private func runPythonValidator(_ manifest: URL) throws {
    try runPython(["-m", "cadence_model.pilot_schema", manifest.path])
  }

  private func runPython(_ arguments: [String]) throws {
    #if os(macOS)
      let process = Process()
      process.currentDirectoryURL = Support.repoRoot.appending(path: "research")
      process.executableURL = Support.repoRoot.appending(path: "work/model-improvement-20261130/.venv/bin/python")
      process.arguments = arguments
      var environment = ProcessInfo.processInfo.environment
      environment["PYTHONPATH"] = ".:audio-head"
      environment["PYTHONDONTWRITEBYTECODE"] = "1"
      process.environment = environment
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      process.waitUntilExit()
      let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      XCTAssertEqual(process.terminationStatus, 0, "Python verification failed: \(output)")
      print(output.trimmingCharacters(in: .whitespacesAndNewlines))
    #else
      throw XCTSkip("Python validator runs on macOS only")
    #endif
  }

  private func checkZip(_ zip: URL, matches folder: URL) throws {
    #if os(macOS)
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
      let out = try Support.tempDir()
      process.arguments = ["-q", zip.path, "-d", out.path]
      try process.run()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, "unzip failed")
      let unzipped = out.appending(path: folder.lastPathComponent)
      XCTAssertEqual(
        try Data(contentsOf: unzipped.appending(path: "manifest.json")),
        try Data(contentsOf: folder.appending(path: "manifest.json")))
      let a = try FileManager.default.contentsOfDirectory(atPath: unzipped.appending(path: "audio").path).sorted()
      let b = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "audio").path).sorted()
      XCTAssertEqual(a, b)
      XCTAssertFalse(a.isEmpty)
      for name in a {
        XCTAssertEqual(
          try Data(contentsOf: unzipped.appending(path: "audio/\(name)")),
          try Data(contentsOf: folder.appending(path: "audio/\(name)")))
      }
      try SchemaValidator.validate(folder: unzipped)
    #endif
  }
}

/// An independent check of `cadence-pilot-export/1`, written from PILOT-SCHEMA.md, so the
/// test does not trust the kit's own types. Works on the raw JSON.
enum SchemaValidator {
  struct Failure: Error, CustomStringConvertible { let description: String }

  static func validate(folder: URL) throws {
    func check(_ ok: Bool, _ message: String) throws { if !ok { throw Failure(description: message) } }
    let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
    let d = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let topKeys: Set = ["schema", "study_id", "participant_code", "visit", "stratum", "age_years", "age_band", "session_date", "app_build", "device_model", "wordlist_id", "visit_plan_id", "consent", "blocks", "guards", "anchors", "notes"]
    try check(Set(d.keys) == topKeys, "top-level keys \(Set(d.keys).symmetricDifference(topKeys))")
    try check(d["schema"] as? String == "cadence-pilot-export/1", "schema")
    let code = try XCTUnwrap(d["participant_code"] as? String)
    try check(ParticipantCodeRegex.matches(code), "participant code")
    let visit = try XCTUnwrap(d["visit"] as? Int)
    try check([1, 2].contains(visit), "visit")
    try check(["natural", "enriched"].contains(d["stratum"] as? String ?? ""), "stratum")
    let age = try XCTUnwrap(d["age_years"] as? Int)
    try check((6...12).contains(age) && d["age_band"] as? String == (age <= 8 ? "6-8" : "9-12"), "age")
    let date = try XCTUnwrap(d["session_date"] as? String)
    try check(date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, "date")
    try check(folder.lastPathComponent == "cadence-pilot-\(code)-v\(visit)-\(date.replacingOccurrences(of: "-", with: ""))", "folder name")
    let consent = try XCTUnwrap(d["consent"] as? [String: Any])
    try check(Set(consent.keys) == ["parent_consent_version", "child_assent", "administered_by"], "consent keys")
    try check(["SLP", "parent"].contains(consent["administered_by"] as? String ?? ""), "administered_by")
    let assent = try XCTUnwrap(consent["child_assent"] as? Bool)

    let prefix = "\(code)-v\(visit)-"
    var ids: [String] = [], files: [String] = []
    func checkFile(_ id: String, _ entry: [String: Any]) throws {
      try check(id.hasPrefix(prefix), "id \(id) prefix")
      ids.append(id)
      if entry["status"] as? String == "skipped" {
        try check(entry["file"] is NSNull, "skipped \(id) has a file")
        return
      }
      let file = try XCTUnwrap(entry["file"] as? String)
      try check(file == "audio/\(id).wav", "file path \(file)")
      let info = try WAV.decode(Data(contentsOf: folder.appending(path: file)))
      try check(info.sampleRate == 16_000 && info.channels == 1 && info.bitsPerSample == 16 && !info.samples.isEmpty, "WAV format \(file)")
      files.append(file)
    }
    let blockKeys: Set = ["block_id", "kind", "word", "pronunciation", "target_index", "target_phone", "position", "status", "attempts"]
    for (group, kind, tries) in [("blocks", "practice", 4), ("anchors", "anchor", 1)] {
      let blocks = try XCTUnwrap(d[group] as? [[String: Any]])
      try check(blocks.count <= 4, "\(group) count")
      for b in blocks {
        try check(Set(b.keys) == blockKeys, "block keys")
        try check(b["kind"] as? String == kind, "kind")
        let phones = try XCTUnwrap(b["pronunciation"] as? [String])
        let index = try XCTUnwrap(b["target_index"] as? Int)
        try check(phones.indices.contains(index) && phones[index] == b["target_phone"] as? String, "target")
        let status = try XCTUnwrap(b["status"] as? String)
        try check(["complete", "incomplete", "refused"].contains(status), "block status")
        let attempts = try XCTUnwrap(b["attempts"] as? [[String: Any]])
        for (n, a) in attempts.enumerated() {
          try check(Set(a.keys) == ["attempt_id", "n", "file", "duration_s", "status"], "attempt keys")
          try check(a["n"] as? Int == n + 1, "attempt n")
          let s = try XCTUnwrap(a["status"] as? String)
          try check(["recorded", "skipped", "retry_unusable"].contains(s), "attempt status")
          if s != "skipped" { try check((a["duration_s"] as? Double ?? 0) > 0, "duration") }
          try checkFile(try XCTUnwrap(a["attempt_id"] as? String), a)
        }
        let recorded = attempts.filter { $0["status"] as? String == "recorded" }.count
        try check(recorded <= tries && (status != "complete" || recorded == tries), "completion")
      }
    }
    let guards = try XCTUnwrap(d["guards"] as? [[String: Any]])
    try check(guards.count <= 4, "guard count")
    for g in guards {
      try check(Set(g.keys) == ["guard_id", "type", "prompted_word", "pronunciation", "target_index", "target_phone", "spoken_word", "file", "status"], "guard keys")
      let type = try XCTUnwrap(g["type"] as? String)
      try check(["wrong_word", "quiet_room", "clap"].contains(type), "guard type")
      if type == "wrong_word" {
        let spoken = try XCTUnwrap(g["spoken_word"] as? String)
        try check(spoken != g["prompted_word"] as? String, "wrong-word script")
      }
      try checkFile(try XCTUnwrap(g["guard_id"] as? String), g)
    }
    try check(Set(ids).count == ids.count, "duplicate IDs")
    try check(assent || files.isEmpty, "audio without assent")
    let onDisk = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "audio").path).map { "audio/\($0)" }
    try check(Set(onDisk) == Set(files), "audio folder has unlisted files")
  }
}

enum ParticipantCodeRegex {
  static func matches(_ s: String) -> Bool {
    s.range(of: "^P-[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{4}$", options: .regularExpression) != nil
  }
}
