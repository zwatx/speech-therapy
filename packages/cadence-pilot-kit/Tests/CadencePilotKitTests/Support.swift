import Foundation
import XCTest

@testable import CadencePilotKit

enum Support {
  static let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let repoRoot = packageRoot.deletingLastPathComponent().deletingLastPathComponent()
  static let pilotDir = repoRoot.appending(path: "work/cadence-rebuild-20261204/pilot")

  static func fixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  static func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "pilotkit-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  /// Removes whitespace outside string literals, so key order and values compare exactly.
  static func compact(_ json: String) -> String {
    var out = "", inString = false, escaped = false
    for c in json {
      if inString {
        out.append(c)
        if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
      } else if c == "\"" {
        inString = true
        out.append(c)
      } else if !c.isWhitespace {
        out.append(c)
      }
    }
    return out
  }

  static func setup(_ code: String = "P-7F3K", visit: Int = 1, anchors: Bool = true) -> VisitSetup {
    VisitSetup(participantCode: code, visit: visit, stratum: .natural, ageYears: 8, administeredBy: .slp, includeAnchors: anchors)
  }

  static func record(_ list: PilotWordList, _ setup: VisitSetup = setup()) -> VisitRecord {
    VisitRecord.make(
      setup: setup, wordList: list, consentVersion: "pc-1", sessionDate: "2026-12-10",
      appBuild: "1.0 (42)", deviceModel: "iPhone17,1", createdAt: Date(timeIntervalSince1970: 1_765_000_000))
  }

  /// The protocol team's real list, when it exists in this checkout.
  static func realWordList() throws -> PilotWordList? {
    let url = pilotDir.appending(path: "wordlist.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try PilotWordList.load(from: url)
  }
}
