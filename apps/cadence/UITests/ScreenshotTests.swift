import XCTest

/// Walks the main flow and attaches a screenshot of each screen, in light and dark.
/// Uses the Debug-only test service, so feedback shown is canned test data, answered the way
/// the positive-only model answers (clear or unsure).
final class ScreenshotTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  @MainActor func testScreensLight() throws { try walk(appearance: "light") }
  @MainActor func testScreensDark() throws { try walk(appearance: "dark") }

  @MainActor
  private func walk(appearance: String) throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test", "-cadence-\(appearance)"]
    app.launch()

    let name = app.textFields["setup.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    shot(app, "01-setup-empty", appearance)
    name.tap()
    name.typeText("Maya\n")
    app.buttons["age.8"].tap()
    shot(app, "02-setup-filled", appearance)
    app.buttons["setup.start"].tap()

    XCTAssertTrue(app.buttons["check.begin"].waitForExistence(timeout: 5))
    shot(app, "03-check-intro", appearance)
    app.buttons["check.begin"].tap()
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    shot(app, "04-check-word", appearance)
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["Didn’t catch that."].waitForExistence(timeout: 5))
    shot(app, "05-check-again", appearance)
    for _ in 0..<9 { recordOnce(record) }
    recordOnce(record)  // "leaf" doesn't match once
    XCTAssertTrue(app.staticTexts["I couldn’t match that to “leaf.”"].waitForExistence(timeout: 5))
    shot(app, "30-check-not-a-match", appearance)
    for _ in 0..<3 { recordOnce(record) }
    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    shot(app, "05b-check-handback", appearance)
    app.buttons["check.results"].tap()

    XCTAssertTrue(app.buttons["results.practice"].waitForExistence(timeout: 5))
    shot(app, "30-check-results", appearance)
    app.swipeUp()
    shot(app, "30-check-results-scrolled", appearance)
    app.buttons["results.practice"].tap()

    XCTAssertTrue(record.waitForExistence(timeout: 5))
    shot(app, "07-practice-ready", appearance)
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "30-practice-unsure", appearance)
    app.buttons["next"].tap()
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "30-practice-clear", appearance)
    app.buttons["next"].tap()
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "30-practice-not-a-match", appearance)

    // Finish the session.
    var steps = 0
    while !app.buttons["summary.done"].exists, steps < 40 {
      if app.buttons["next"].exists {
        app.buttons["next"].tap()
      } else if record.exists {
        recordOnce(record)
      }
      steps += 1
    }
    XCTAssertTrue(app.buttons["summary.done"].waitForExistence(timeout: 5))
    shot(app, "30-session-summary", appearance)
    app.buttons["summary.done"].tap()

    XCTAssertTrue(app.buttons["home.practice"].waitForExistence(timeout: 5))
    shot(app, "30-home", appearance)
    app.swipeUp()
    shot(app, "30-home-scrolled", appearance)
    app.swipeDown()

    let rRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'R sound'")).firstMatch
    if rRow.waitForExistence(timeout: 3) {
      rRow.tap()
      sleep(2)  // let the diagram animate in
      shot(app, "14-sound-detail", appearance)
      app.swipeUp()
      shot(app, "30-sound-detail-progress", appearance)
      app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    let settings = app.buttons["Settings"]
    if settings.waitForExistence(timeout: 3) {
      settings.tap()
      sleep(1)
      shot(app, "16-settings", appearance)
    }
  }

  @MainActor
  private func shot(_ app: XCUIApplication, _ name: String, _ appearance: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "\(name)-\(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  private func recordOnce(_ record: XCUIElement) {
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    waitLabel(record, "Record")
    record.tap()
    waitLabel(record, "Stop")
    record.tap()
    let ready = NSPredicate { _, _ in !record.exists || record.label == "Record" }
    XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 5)
  }

  @MainActor
  private func waitLabel(_ element: XCUIElement, _ label: String) {
    let expectation = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", label), object: element)
    XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed)
  }
}
