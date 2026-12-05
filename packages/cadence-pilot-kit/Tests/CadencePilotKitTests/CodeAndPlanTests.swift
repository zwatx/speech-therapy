import XCTest

@testable import CadencePilotKit

final class ParticipantCodeTests: XCTestCase {
  func testGeneratedCodesMatchFormat() {
    let allowed = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    for _ in 0..<2_000 {
      let code = ParticipantCode.generate()
      XCTAssertTrue(ParticipantCode.isValid(code), code)
      XCTAssertTrue(code.hasPrefix("P-"))
      XCTAssertTrue(code.dropFirst(2).allSatisfy(allowed.contains))
      XCTAssertEqual(code.count, 6)
    }
  }

  func testValidationAndNormalizing() {
    XCTAssertTrue(ParticipantCode.isValid("P-7F3K"))
    for bad in ["P-7F3", "P-7F3KK", "X-7F3K", "P_7F3K", "P-0ABC", "P-1ABC", "P-IABC", "P-LABC", "P-OABC", "p-7f3k", ""] {
      XCTAssertFalse(ParticipantCode.isValid(bad), bad)
    }
    XCTAssertEqual(ParticipantCode.normalize(" p-7f3k "), "P-7F3K")
    XCTAssertEqual(ParticipantCode.normalize("7f3k"), "P-7F3K")
  }
}

final class PlanSelectionTests: XCTestCase {
  func lists() throws -> [PilotWordList] {
    [try PilotWordList.bundledSample()] + [try Support.realWordList()].compactMap { $0 }
  }

  func testDeterministicFromCodeAndSameAcrossVisits() throws {
    for list in try lists() {
      for code in ["P-7F3K", "P-2222", "P-ZZZZ", "P-AB3C"] {
        let first = list.planID(for: code)
        for _ in 0..<5 { XCTAssertEqual(list.planID(for: code), first) }
        let v1 = Support.record(list, Support.setup(code, visit: 1))
        let v2 = Support.record(list, Support.setup(code, visit: 2))
        XCTAssertEqual(v1.manifest.visitPlanID, first)
        XCTAssertEqual(v2.manifest.visitPlanID, first)
        let w1 = Set(v1.manifest.blocks.map(\.word)), w2 = Set(v2.manifest.blocks.map(\.word))
        XCTAssertEqual(w1.count, 4)
        XCTAssertTrue(w1.isDisjoint(with: w2), "\(code) repeats a word across visits")
      }
    }
    // A fixed known value, so a change to the hash is noticed.
    XCTAssertEqual(StableHash.fnv1a64(""), 0xcbf2_9ce4_8422_2325)
    XCTAssertEqual(StableHash.fnv1a64("a"), 0xaf63_dc4c_8601_ec8c)
  }

  func testPlansAreUsedEvenlyAcrossCodes() throws {
    var generator = SeededGenerator(seed: 42)
    for list in try lists() {
      let n = 30_000
      var counts: [String: Int] = [:]
      for _ in 0..<n { counts[list.planID(for: ParticipantCode.generate(using: &generator)), default: 0] += 1 }
      XCTAssertEqual(Set(counts.keys), Set(list.pairIDs))
      let expected = Double(n) / Double(list.pairIDs.count)
      for (plan, count) in counts {
        XCTAssertEqual(Double(count), expected, accuracy: expected * 0.04, "plan \(plan) of \(list.listID)")
      }
    }
  }

  func testEachChildGetsBalancedWords() throws {
    for list in try lists() {
      for id in list.pairIDs {
        let words = list.practiceWords(planID: id, visit: 1) + list.practiceWords(planID: id, visit: 2)
        XCTAssertEqual(words.count, 8)
        XCTAssertEqual(Set(words.map(\.word)).count, 8)
        XCTAssertEqual(words.filter { $0.targetPhone == "S" }.count, 4, "\(list.listID) \(id)")
        XCTAssertEqual(Dictionary(grouping: words, by: \.position).values.map(\.count).sorted(), [2, 3, 3])
      }
    }
  }

  func testRealListLoadsWhenPresent() throws {
    guard let real = try Support.realWordList() else { throw XCTSkip("protocol wordlist.json not in this checkout") }
    XCTAssertEqual(real.schema, "cadence-pilot-words/1")
    XCTAssertGreaterThanOrEqual(real.pairIDs.count, 1)
    XCTAssertEqual(real.anchors(visit: 1).count, 4)
  }

  func testTargetLetters() throws {
    func letters(_ list: PilotWordList, _ word: String) -> String? {
      let entry = (list.words + list.guardWords + list.anchorWords).first { $0.word == word }!
      guard let r = TargetLetters.range(in: entry) else { return nil }
      return String(Array(word)[r])
    }
    let list = try PilotWordList.bundledSample()
    XCTAssertEqual(letters(list, "sun"), "s")
    XCTAssertEqual(letters(list, "pencil"), "c")
    XCTAssertEqual(letters(list, "basket"), "s")
    XCTAssertEqual(letters(list, "cheese"), "s")
    XCTAssertEqual(letters(list, "music"), "s")
    XCTAssertEqual(letters(list, "zoo"), "z")
    XCTAssertEqual(letters(list, "lizard"), "z")
  }
}

/// SplitMix64, for reproducible random codes in tests.
struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
