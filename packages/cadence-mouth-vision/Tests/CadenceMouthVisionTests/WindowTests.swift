import Foundation
import Testing

@testable import CadenceMouthVision

func state(_ t: Double, _ p: Double, clear: Bool = true) -> MouthState {
  let e = info().estimate(from: [p, 0, 0, 0, 0, 0, 0, 1])!
  return MouthState(
    timestamp: t, visibility: clear ? .clear : .unclear(.tooDark), articulators: e, confidence: 1)
}

@Suite struct WindowTests {
  let label = ArticulatorLabel.teethUpperVisible

  @Test func seenNeedsTwoSeenFrames() {
    let s = [state(0.10, 0.9), state(0.12, 0.5), state(0.14, 0.95), state(0.5, 0.95)]
    #expect(MouthWindow.summarize(s, label: label, from: 0.1, to: 0.14) == .seen)
    let one = [state(0.10, 0.9), state(0.12, 0.5), state(0.14, 0.5)]
    #expect(MouthWindow.summarize(one, label: label, from: 0.1, to: 0.14) == .unsure)
  }

  @Test func notSeenOnlyWhenEveryClearFrameSaysSo() {
    let s = [state(0.10, 0.1), state(0.12, 0.05), state(0.14, 0.1)]
    #expect(MouthWindow.summarize(s, label: label, from: 0.1, to: 0.14) == .notSeen)
    let mixed = s + [state(0.13, 0.5)]
    #expect(MouthWindow.summarize(mixed, label: label, from: 0.1, to: 0.14) == .unsure)
  }

  @Test func failsClosed() {
    // Unclear frames don't count, and too few clear frames gives couldNotSee.
    let s = [state(0.10, 0.9, clear: false), state(0.12, 0.9, clear: false), state(0.14, 0.9)]
    #expect(MouthWindow.summarize(s, label: label, from: 0.1, to: 0.14) == .couldNotSee)
    #expect(MouthWindow.summarize([], label: label, from: 0.1, to: 0.14) == .couldNotSee)
    #expect(MouthWindow.summarize(s, label: label, from: 0.2, to: 0.1) == .couldNotSee)
  }

  @Test func rejectsPaddingDuplicatesAndIncompleteCoverage() {
    for times in [[0.09, 0.11, 0.15], [0.10, 0.10, 0.14], [0.101, 0.102, 0.103]] {
      #expect(MouthWindow.summarize(times.map { state($0, 1) }, label: label,
        from: 0.1, to: 0.14) == .couldNotSee)
    }
    var clear = [state(0.10, 1), state(0.12, 1), state(0.14, 1)]
    clear[1].confidence = 0
    #expect(MouthWindow.summarize(clear, label: label, from: 0.1, to: 0.14) == .couldNotSee)
    #expect(MouthWindow.summarize(clear, label: label, from: 0.1, to: 0.1) == .couldNotSee)
  }

  @Test func paddingIncludesNeighbours() {
    let s = [state(0.07, 0.9), state(0.12, 0.9), state(0.17, 0.9), state(0.30, 0.9)]
    #expect(MouthWindow.states(s, from: 0.1, to: 0.14).count == 3)
    var rules = MouthWindow.Rules()
    rules.padding = 0
    #expect(MouthWindow.states(s, from: 0.1, to: 0.14, rules: rules).count == 1)
  }
}
