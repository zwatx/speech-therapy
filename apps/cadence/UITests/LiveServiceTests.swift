import XCTest

/// End to end against a real analysis service listening on this Mac (default
/// http://127.0.0.1:8765, or CADENCE_SERVICE_URL). Uses the real HTTPAnalysisService with a
/// bundled public fixture instead of the microphone ("bread", target R).
///
/// Skipped unless CADENCE_LIVE_SERVICE=1. Run with:
///   TEST_RUNNER_CADENCE_LIVE_SERVICE=1 xcodebuild … -only-testing:CadenceUITests/LiveServiceTests test
final class LiveServiceTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor
  func testBreadFixtureGetsARealVerdict() throws {
    let environment = ProcessInfo.processInfo.environment
    try XCTSkipUnless(
      environment["CADENCE_LIVE_SERVICE"] == "1",
      "Set CADENCE_LIVE_SERVICE=1 with a service running on 127.0.0.1:8765.")
    let fixture = try XCTUnwrap(
      Bundle(for: Self.self).path(forResource: "public_bread", ofType: "wav"),
      "public_bread.wav must be in the UI-test bundle")

    let app = XCUIApplication()
    app.launchArguments = ["-CadenceFixtureAudio", fixture, "-CadencePracticeWord", "bread"]
    if let url = environment["CADENCE_SERVICE_URL"] {
      app.launchArguments += ["-cadence-service-url", url]
    }
    app.launch()

    // Setup, then straight to the R sound.
    XCTAssertTrue(app.buttons["age.8"].waitForExistence(timeout: 10))
    app.buttons["age.8"].tap()
    app.buttons["Skip and choose a sound"].tap()
    let pick = app.descendants(matching: .any).matching(identifier: "pick.r").firstMatch
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "pick.b").firstMatch.waitForExistence(timeout: 5))
    for _ in 0..<8 where !pick.isHittable { app.swipeUp() }
    pick.tap()
    XCTAssertTrue(app.buttons["home.practice"].waitForExistence(timeout: 5))
    app.buttons["home.practice"].tap()

    // The first word is "bread"; "record" then "stop" hands the fixture to the service.
    XCTAssertTrue(app.staticTexts["bread"].waitForExistence(timeout: 5))
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    record.tap()
    XCTAssertEqual(
      XCTWaiter().wait(
        for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Stop'"), object: record)],
        timeout: 5), .completed)
    record.tap()

    let headline = app.staticTexts["feedback.headline"]
    XCTAssertTrue(headline.waitForExistence(timeout: 60), "no answer rendered")
    let debug = app.descendants(matching: .any).matching(identifier: "debug.verdict").firstMatch
    XCTAssertTrue(debug.waitForExistence(timeout: 5))
    let line = debug.label
    add(XCTAttachment(string: "headline: \(headline.label)\n\(line)"))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "30-live-service-bread"
    shot.lifetime = .keepAlways
    add(shot)

    XCTAssertFalse(line.contains("error=true"), "the service was not reachable: \(line)")
    XCTAssertFalse(line.contains("model=preview"), "a preview answer leaked into a live run")
    XCTAssertFalse(line.contains("model=none"), "no model version in the answer: \(line)")
    XCTAssertNotEqual(headline.label, "Feedback is off right now.")
    // The positive-only model never returns an error verdict, so the child never sees one.
    if line.contains("positive-only") {
      XCTAssertTrue(
        line.contains("verdict=correct") || line.contains("verdict=unsure"),
        "a positive-only model returned an error verdict: \(line)")
      XCTAssertFalse(headline.label.hasPrefix("Let’s try the"), headline.label)
    }
    if line.contains("heard=none") || line.contains("pattern=none") {
      XCTAssertFalse(
        headline.label.contains("sounded like"),
        "a respelling was shown without a named substitute: \(headline.label)")
    }
  }
}
