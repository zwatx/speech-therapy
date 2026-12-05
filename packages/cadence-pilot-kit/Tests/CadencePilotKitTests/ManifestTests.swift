import XCTest

@testable import CadencePilotKit

final class ManifestTests: XCTestCase {
  /// The golden file is the schema's example (PILOT-SCHEMA.md §2) extended with a re-asked
  /// try, a skipped try and a skipped nonspeech guard. Keys, order and values must match.
  func testEncodingMatchesGoldenExactly() throws {
    let sun = PilotWord(word: "sun", pronunciation: ["S", "AH", "N"], targetIndex: 0, targetPhone: "S", position: "initial")
    let cheese = PilotWord(word: "cheese", pronunciation: ["CH", "IY", "Z"], targetIndex: 2, targetPhone: "Z", position: "final")
    func a(_ block: String, _ n: Int, _ d: Double?, _ s: AttemptStatus) -> Attempt {
      let id = "P-7F3K-v1-\(block)-a\(n)"
      return Attempt(attemptID: id, n: n, file: s == .skipped ? nil : "audio/\(id).wav", durationS: d, status: s)
    }
    let manifest = ExportManifest(
      studyID: "cadence-sz-pilot-1", participantCode: "P-7F3K", visit: 1, stratum: .natural,
      ageYears: 8, ageBand: "6-8", sessionDate: "2026-12-10", appBuild: "1.0 (42)",
      deviceModel: "iPhone17,1", wordlistID: "sz-pilot-v1", visitPlanID: "A",
      consent: ConsentRecord(parentConsentVersion: "pc-1", childAssent: true, administeredBy: .slp),
      blocks: [
        Block(blockID: "B1", kind: .practice, word: sun, status: .complete, attempts: [
          a("B1", 1, 1.21, .recorded), a("B1", 2, 0.84, .retryUnusable), a("B1", 3, 1.1, .recorded),
          a("B1", 4, 1.305, .recorded), a("B1", 5, 1.02, .recorded),
        ]),
        Block(blockID: "B2", kind: .practice, word: cheese, status: .incomplete, attempts: [
          a("B2", 1, 0.9, .recorded), a("B2", 2, nil, .skipped),
        ]),
      ],
      guards: [
        GuardTrial(guardID: "P-7F3K-v1-G1", type: .wrongWord, prompted: sun, spokenWord: "moon", file: "audio/P-7F3K-v1-G1.wav", status: .recorded),
        GuardTrial(guardID: "P-7F3K-v1-G3", type: .quietRoom, prompted: sun, spokenWord: nil),
      ],
      anchors: [], notes: "free text from the adult, optional, no identifying info")

    let golden = String(decoding: try Support.fixture("golden-manifest.json"), as: UTF8.self)
    let encoded = String(decoding: try manifest.encoded(), as: UTF8.self)
    XCTAssertEqual(Support.compact(encoded), Support.compact(golden))

    let decoded = try JSONDecoder().decode(ExportManifest.self, from: Data(golden.utf8))
    XCTAssertEqual(decoded, manifest)
    // The ordered writer and the Codable keys agree.
    XCTAssertEqual(try JSONDecoder().decode(ExportManifest.self, from: manifest.encoded()), manifest)
    XCTAssertNotNil(try JSONSerialization.jsonObject(with: manifest.encoded()))
  }

  func testStringsAreEscaped() throws {
    var manifest = Support.record(try PilotWordList.bundledSample()).manifest
    manifest.notes = "line one\n\"quoted\" \\ tab\t bell\u{07} caf\u{e9}"
    let decoded = try JSONDecoder().decode(ExportManifest.self, from: manifest.encoded())
    XCTAssertEqual(decoded.notes, manifest.notes)
  }

  func testFolderNameAndAgeBand() {
    let list = try! PilotWordList.bundledSample()
    let record = Support.record(list)
    XCTAssertEqual(record.manifest.folderName, "cadence-pilot-P-7F3K-v1-20261210")
    XCTAssertEqual(ExportManifest.ageBand(for: 6), "6-8")
    XCTAssertEqual(ExportManifest.ageBand(for: 8), "6-8")
    XCTAssertEqual(ExportManifest.ageBand(for: 9), "9-12")
    XCTAssertEqual(ExportManifest.ageBand(for: 12), "9-12")
  }

  func testBundledConsentDecodesAndMatchesProtocolCopy() throws {
    let bundled = try ConsentText.bundled()
    XCTAssertFalse(bundled.version.isEmpty)
    let source = Support.pilotDir.appending(path: "consent/strings.json")
    guard FileManager.default.fileExists(atPath: source.path) else {
      throw XCTSkip("protocol consent strings not in this checkout")
    }
    XCTAssertEqual(try ConsentText.load(from: source), bundled, "Bundled consent is out of date: copy pilot/consent/strings.json into Resources/consent-strings.json")
  }
}
