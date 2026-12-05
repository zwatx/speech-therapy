import XCTest

@testable import CadencePilotKit

final class StatusTests: XCTestCase {
  var record: VisitRecord!

  override func setUpWithError() throws {
    record = Support.record(try PilotWordList.bundledSample())
  }

  func testStartingStateIsWhatAnEarlyEndExports() {
    XCTAssertEqual(record.steps.count, 4 + 4 + 4)
    XCTAssertTrue(record.manifest.blocks.allSatisfy { $0.status == .incomplete && $0.attempts.isEmpty })
    XCTAssertEqual(record.manifest.guards.map(\.type), [.wrongWord, .wrongWord, .quietRoom, .clap])
    XCTAssertTrue(record.manifest.guards.allSatisfy { $0.status == .skipped && $0.file == nil })
    XCTAssertEqual(record.manifest.guards.map(\.spokenWord), ["moon", "bed", nil, nil])
    XCTAssertEqual(record.manifest.anchors.map(\.blockID), ["A1", "A2", "A3", "A4"])
    XCTAssertEqual(record.currentStep, .practice(0))
  }

  func testFourRecordedTriesCompleteABlock() {
    XCTAssertTrue(record.canHearModel)
    for n in 1...4 {
      XCTAssertEqual(record.nextTakeID, "P-7F3K-v1-B1-a\(n)")
      XCTAssertEqual(record.addTake(durationS: 1.2345, usable: true), .recorded)
      XCTAssertFalse(record.canHearModel, "Hear it is allowed before the first try only")
    }
    // A fifth take is ignored: the block is full.
    record.addTake(durationS: 1, usable: true)
    XCTAssertEqual(record.manifest.blocks[0].attempts.count, 4)
    XCTAssertEqual(record.manifest.blocks[0].attempts[0].durationS, 1.235)
    record.advance()
    XCTAssertEqual(record.manifest.blocks[0].status, .complete)
    XCTAssertEqual(record.currentStep, .practice(1))
  }

  func testUnusableTakeIsKeptAndReasked() {
    XCTAssertEqual(record.addTake(durationS: 1, usable: false), .retryUnusable)
    XCTAssertFalse(record.canHearModel)
    for _ in 1...4 { record.addTake(durationS: 1, usable: true) }
    let block = record.manifest.blocks[0]
    XCTAssertEqual(block.attempts.map(\.n), [1, 2, 3, 4, 5])
    XCTAssertEqual(block.attempts.map(\.status), [.retryUnusable, .recorded, .recorded, .recorded, .recorded])
    XCTAssertEqual(block.attempts[0].file, "audio/P-7F3K-v1-B1-a1.wav")
    record.advance()
    XCTAssertEqual(record.manifest.blocks[0].status, .complete)
  }

  func testSkippedTryMakesBlockIncomplete() {
    record.addTake(durationS: 1, usable: true)
    XCTAssertNil(record.skip())
    record.addTake(durationS: 1, usable: true)
    record.addTake(durationS: 1, usable: true)
    XCTAssertTrue(VisitRecord.isFull(record.manifest.blocks[0]))
    record.advance()
    let block = record.manifest.blocks[0]
    XCTAssertEqual(block.status, .incomplete)
    XCTAssertEqual(block.attempts[1], Attempt(attemptID: "P-7F3K-v1-B1-a2", n: 2, file: nil, durationS: nil, status: .skipped))
  }

  func testRefusedBlockKeepsItsTries() {
    record.addTake(durationS: 1, usable: true)
    record.refuseBlock()
    XCTAssertEqual(record.manifest.blocks[0].status, .refused)
    XCTAssertEqual(record.manifest.blocks[0].attempts.count, 1)
    XCTAssertEqual(record.currentStep, .practice(0))
    XCTAssertNil(record.nextTakeID)
    record.skip()
    XCTAssertEqual(record.manifest.blocks[0].attempts.count, 1)
    record.advance() // Adult affirmed that the child wants to continue.
    XCTAssertEqual(record.currentStep, .practice(1))
  }

  func testCapturedGuardsCannotBeReplacedOrSkipped() {
    for _ in 0..<4 { record.refuseBlock(); record.advance() }
    for usable in [false, true] {
      let id = record.nextTakeID!
      record.addTake(durationS: 1, usable: usable)
      let captured = record!
      XCTAssertNil(record.nextTakeID)
      record.addTake(durationS: 2, usable: true)
      record.skip()
      XCTAssertEqual(record, captured)
      XCTAssertTrue(record.audioFiles.contains("audio/\(id).wav"))
      record.advance()
    }
    record.skip()
    XCTAssertEqual(record.currentStep, .guardTrial(3))
  }

  func testCompletionSurvivesEarlyFinishAndLateRefusal() {
    for _ in 0..<4 { record.addTake(durationS: 1, usable: true) }
    XCTAssertEqual(record.manifest.blocks[0].status, .complete)
    record.refuseBlock()
    record.endEarly()
    XCTAssertEqual(record.manifest.blocks[0].status, .complete)
  }

  func testEndEarly() {
    record.addTake(durationS: 1, usable: true)
    record.addTake(durationS: 1, usable: true)
    record.endEarly()
    XCTAssertEqual(record.phase, .finished)
    XCTAssertNil(record.currentStep)
    XCTAssertEqual(record.manifest.blocks.map(\.status), [.incomplete, .incomplete, .incomplete, .incomplete])
    XCTAssertEqual(record.manifest.blocks[0].attempts.count, 2)
    XCTAssertTrue(record.manifest.guards.allSatisfy { $0.status == .skipped })
    XCTAssertTrue(record.manifest.anchors.allSatisfy { $0.status == .incomplete && $0.attempts.isEmpty })
  }

  func testChildSaysNo() {
    record.recordAssentRefused()
    XCTAssertFalse(record.manifest.consent.childAssent)
    XCTAssertTrue(record.manifest.blocks.allSatisfy { $0.status == .refused && $0.attempts.isEmpty })
    XCTAssertTrue(record.manifest.guards.isEmpty)
    XCTAssertTrue(record.manifest.anchors.isEmpty)
    XCTAssertTrue(record.audioFiles.isEmpty)
    XCTAssertEqual(record.phase, .finished)
  }

  func testAnchorsTakeOneTryAndCanBeLeftOut() throws {
    for _ in 0..<4 { record.refuseBlock(); record.advance() }
    while case .guardTrial = record.currentStep! { record.skip() }
    XCTAssertEqual(record.currentStep, .anchor(0))
    XCTAssertEqual(record.nextTakeID, "P-7F3K-v1-A1-a1")
    record.addTake(durationS: 1, usable: true)
    XCTAssertTrue(VisitRecord.isFull(record.manifest.anchors[0]))
    record.advance()
    XCTAssertEqual(record.manifest.anchors[0].status, .complete)

    let none = Support.record(try PilotWordList.bundledSample(), Support.setup(anchors: false))
    XCTAssertTrue(none.manifest.anchors.isEmpty)
    XCTAssertEqual(none.steps.count, 8)
  }

  func testTally() {
    record.addTake(durationS: 1, usable: false)
    for _ in 0..<3 { record.addTake(durationS: 1, usable: true) }
    record.skip()
    record.advance()
    record.refuseBlock()
    let t = record.tally
    XCTAssertEqual(t, VisitRecord.Tally(completeBlocks: 0, refusedBlocks: 1, recorded: 3, skipped: 1, reasked: 1, guardsRecorded: 0))
  }
}

final class CopyTests: XCTestCase {
  /// The pilot is silent: no message after a try may judge how the word sounded.
  func testSessionCopyIsNeutral() {
    let judging = ["correct", "right", "wrong", "perfect", "better", "almost", "close", "good s", "well done", "mistake", "error", "clear", "score"]
    for text in SessionCopy.all {
      for word in judging { XCTAssertFalse(text.lowercased().contains(word), "\"\(text)\" contains \"\(word)\"") }
    }
    XCTAssertEqual(SessionCopy.afterTake(done: 1, of: 4, isLastBlock: false), "Got it! Say it again.")
    XCTAssertEqual(SessionCopy.afterTake(done: 4, of: 4, isLastBlock: false), "Great job, next word!")
  }
}
