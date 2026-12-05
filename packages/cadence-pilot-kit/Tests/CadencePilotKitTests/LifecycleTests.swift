import XCTest
@testable import CadencePilotKit

@MainActor
private final class ControlledCapture: AudioCapture {
  var permission: CheckedContinuation<Bool, Never>?
  var starts = 0
  var samples: [Float] = []
  func requestPermission() async -> Bool {
    await withCheckedContinuation { permission = $0 }
  }
  func start() throws { starts += 1 }
  func drain() -> [Float] { defer { samples = [] }; return samples }
  func stop() {}
}

@MainActor
private final class SilentPrompt: PromptPlayback {
  var pending: CheckedContinuation<Void, Never>?
  func say(_ word: String) async {
    await withCheckedContinuation { pending = $0 }
  }
  func stop() { pending?.resume(); pending = nil }
}

@MainActor
final class LifecycleTests: XCTestCase {
  func testDepartureDuringPermissionAndRapidTaps() async throws {
    let capture = ControlledCapture()
    let flow = try PilotFlow(configuration: .init(storeRoot: Support.tempDir(), audio: .synthetic([])),
                             captureOverride: capture) { _ in }
    flow.setup = Support.setup()
    flow.childAgreed()
    for screen in [PilotFlow.Screen.micCheck, .session] {
      flow.screen = screen
      let operation = Task {
        if screen == .micCheck { await flow.runMicCheck() } else { await flow.recordTake() }
      }
      while capture.permission == nil { await Task.yield() }
      XCTAssertTrue(flow.audioBusy)
      await flow.runMicCheck()
      await flow.recordTake()
      await flow.hearIt()
      flow.suspend()
      capture.permission?.resume(returning: true)
      capture.permission = nil
      await operation.value
      XCTAssertFalse(flow.audioBusy)
      XCTAssertEqual(capture.starts, 0)
      XCTAssertNil(flow.micLevel)
      XCTAssertTrue(flow.record!.audioFiles.isEmpty)
      await flow.recordTake() // While backgrounded.
      flow.becameActive()
    }
  }

  func testPromptAndCaptureAreMutuallyExclusiveAndInterruptionDiscardsTake() async throws {
    let capture = ControlledCapture()
    let prompt = SilentPrompt()
    let flow = try PilotFlow(configuration: .init(storeRoot: Support.tempDir(), audio: .synthetic([])),
                             captureOverride: capture, promptOverride: prompt) { _ in }
    flow.setup = Support.setup()
    flow.childAgreed()
    flow.startSession()
    let playback = Task { await flow.hearIt() }
    while prompt.pending == nil { await Task.yield() }
    await flow.recordTake()
    XCTAssertNil(capture.permission)
    flow.audioInterruption(began: true)
    await playback.value
    flow.audioInterruption(began: false)
    let recording = Task { await flow.recordTake() }
    while capture.permission == nil { await Task.yield() }
    capture.permission?.resume(returning: true)
    while !flow.recorder.isRecording { await Task.yield() }
    await flow.hearIt()
    XCTAssertNil(prompt.pending)
    flow.audioInterruption(began: true)
    await recording.value
    XCTAssertTrue(try XCTUnwrap(flow.store.visits().first).audioFiles.isEmpty)
    XCTAssertFalse(flow.audioBusy)
  }

  func testNoBuffersAndInterruptedTakeAreDiscarded() async throws {
    let capture = ControlledCapture()
    let recorder = TakeRecorder(capture: capture)
    do {
      _ = try await recorder.record(.fixed(0.08))
      XCTFail("A stalled stream should time out")
    } catch CaptureError.noInput {}
    capture.samples = Array(repeating: 0.1, count: 1600)
    let take = Task { try await recorder.record(.fixed(3)) }
    try await Task.sleep(for: .milliseconds(100))
    recorder.stop()
    do {
      _ = try await take.value
      XCTFail("Cancellation returned partial audio")
    } catch is CancellationError {}
    XCTAssertFalse(recorder.isRecording)
  }

  func testStudyResourcesFailClosed() throws {
    XCTAssertThrowsError(try PilotFlow(configuration: .init(storeRoot: Support.tempDir())) { _ in })
    var configuration = PilotKitConfiguration(
      wordListURL: Support.pilotDir.appending(path: "wordlist.json"),
      consentURL: Support.pilotDir.appending(path: "consent/strings.json"), storeRoot: try Support.tempDir(),
      approvedBuild: "test", approvedConsentVersion: "pc-1", appBuild: "test")
    XCTAssertThrowsError(try PilotFlow(configuration: configuration) { _ in })
    var approved = try ConsentText.load(from: XCTUnwrap(configuration.consentURL))
    approved.draft = false
    let url = configuration.storeRoot.appending(path: "test-consent.json")
    try JSONEncoder().encode(approved).write(to: url)
    configuration.consentURL = url
    configuration.approvedConsentVersion = approved.version
    XCTAssertNoThrow(try PilotFlow(configuration: configuration) { _ in })
    configuration.approvedBuild = "different"
    XCTAssertThrowsError(try PilotFlow(configuration: configuration) { _ in })
    configuration.approvedBuild = "test"
    configuration.approvedConsentVersion = "different"
    XCTAssertThrowsError(try PilotFlow(configuration: configuration) { _ in })
    let rehearsal = try PilotFlow(configuration: .init(storeRoot: Support.tempDir(), audio: .synthetic([]))) { _ in }
    XCTAssertFalse((6...12).contains(rehearsal.setup.ageYears))
  }
}
