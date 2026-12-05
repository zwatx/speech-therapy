import XCTest

/// The real microphone recorder and HTTP client, with the feedback service unreachable.
/// Nothing is saved (`-cadence-memory-store`, Debug only). Checks that the app says feedback
/// is unavailable, still lets the child record and replay, and never shows a verdict.
final class LivePathTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor func testServiceDownStillAllowsPracticeLight() throws { try run(appearance: "light") }
  @MainActor func testServiceDownStillAllowsPracticeDark() throws { try run(appearance: "dark") }

  @MainActor
  private func run(appearance: String) throws {
    let app = XCUIApplication()
    // Nothing listens on the discard port, so every request fails fast.
    // Tap to start and stop (the accessibility setting), so the permission prompt can't
    // swallow a held press.
    app.launchArguments = [
      "-cadence-memory-store", "-cadence-service-url", "http://127.0.0.1:9", "-cadence-\(appearance)",
      "-cadence.holdToTalk", "NO",
    ]
    app.launch()

    app.completeOnboarding(name: nil, age: 7, startCheck: true)
    XCTAssertTrue(app.buttons["check.begin"].waitForExistence(timeout: 5))
    app.buttons["check.begin"].tap()

    // The check needs the service, so it says so instead of running.
    XCTAssertTrue(app.staticTexts["Cadence can’t listen right now"].waitForExistence(timeout: 10))
    app.buttons["Practice without feedback"].tap()

    // Straight to a sound of their choosing.
    // S has a live sound guide; scroll the list to it.
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "pick.b").firstMatch.waitForExistence(timeout: 5))
    let pick = app.descendants(matching: .any).matching(identifier: "pick.s").firstMatch
    for _ in 0..<6 where !pick.isHittable { app.swipeUp() }
    pick.tap()

    // Record with the real microphone (allow it if asked).
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    record.tap()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = springboard.alerts.buttons["Allow"].firstMatch
    if allow.waitForExistence(timeout: 2) { allow.tap() }
    let stop = NSPredicate(format: "label == 'Stop'")
    let recording = XCTNSPredicateExpectation(predicate: stop, object: record)
    if XCTWaiter().wait(for: [recording], timeout: 5) != .completed {
      // The first tap was used up by the permission prompt.
      record.tap()
      XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: stop, object: record)], timeout: 5), .completed)
    }
    let live = XCTAttachment(screenshot: app.screenshot())
    live.name = "18-practice-recording-guide-\(appearance)"
    live.lifetime = .keepAlways
    add(live)
    XCTAssertTrue(
      app.descendants(matching: .any).matching(identifier: "acoustic-guide").firstMatch.exists,
      "the live guide shows for S")
    // Stop by hand if the five-second limit hasn't already finished the try.
    if record.exists, record.label == "Stop" { record.tap() }

    let headline = app.staticTexts["feedback.headline"]
    XCTAssertTrue(headline.waitForExistence(timeout: 20))
    XCTAssertEqual(headline.label, "Feedback is off right now.")
    XCTAssertTrue(app.buttons["playback"].exists, "the try can still be played back")
    XCTAssertFalse(app.staticTexts["Clear"].exists)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "17-practice-no-feedback-\(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
