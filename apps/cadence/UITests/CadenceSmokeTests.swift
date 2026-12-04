import XCTest

/// First run → sound check → results → practice with feedback → home, with positive-only
/// answers and with a model that returns error verdicts.
/// Uses the Debug-only `-cadence-ui-test` launch argument: an in-memory store, a silent
/// recorder and canned analysis answers (never available in a normal run).
final class CadenceSmokeTests: XCTestCase {
  override func setUp() {
    continueAfterFailure = false
  }

  /// The default test service answers like the positive-only model: clear or unsure only.
  @MainActor
  func testFirstRunCheckAndPractice() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test"]
    app.launch()
    setUpProfile(app)

    // Sound check: a quiet retry, nine words, one unmatched "leaf", then leaf, rabbit, thumb.
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["Didn’t catch that."].waitForExistence(timeout: 5))
    for _ in 0..<9 { recordOnce(record) }
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["I couldn’t match that to “leaf.”"].waitForExistence(timeout: 5))
    for _ in 0..<3 { recordOnce(record) }

    // Results: clear leads; nothing is called wrong; unsure sounds are suggested.
    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    app.buttons["check.results"].tap()
    XCTAssertTrue(app.staticTexts["How the check went"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["results.lead"].label, "8 of 12 sounds came through clearly.")
    XCTAssertTrue(app.staticTexts["Not clear yet"].exists)
    XCTAssertFalse(app.staticTexts["Might need practice"].exists)
    let practice = app.buttons["results.practice"]
    XCTAssertEqual(practice.label, "Practice TH, R and L")
    // A grown-up can change the suggestion.
    app.buttons["results.choice.l"].tap()
    XCTAssertEqual(practice.label, "Practice TH and R")
    XCTAssertTrue(
      app.staticTexts.containing(
        NSPredicate(format: "label == %@", "We couldn’t hear a clear R in “rabbit” yet")
      ).firstMatch.exists
        || app.buttons.containing(
          NSPredicate(format: "label CONTAINS %@", "We couldn’t hear a clear R in “rabbit” yet")
        ).firstMatch.exists)
    practice.tap()

    // Practice TH: unsure is neutral, clear is celebrated, an unmatched word blames no one.
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    recordOnce(record)
    let headline = app.staticTexts["feedback.headline"]
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "I couldn’t hear a clear TH that time.")
    XCTAssertTrue(app.buttons["playback"].exists)
    app.buttons["next"].tap()
    recordOnce(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.lowercased().contains("clear"), headline.label)
    XCTAssertFalse(headline.label.contains("couldn’t"), headline.label)
    app.buttons["next"].tap()
    recordOnce(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.hasPrefix("I couldn’t match that to “"), headline.label)
    XCTAssertFalse(app.buttons["next"].exists)  // not a try: record stays the main action

    // Close the session; home shows the sound with progress out of every heard try.
    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.practice"].exists)
    XCTAssertTrue(app.staticTexts["1 of 3 clear"].exists)  // the check’s try counts too
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "8 clear, 4 not clear yet"))
        .firstMatch.exists)
  }

  /// A model that returns error verdicts still works: named and unnamed errors.
  @MainActor
  func testErrorVerdictsStillWork() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test", "-cadence-ui-test-errors"]
    app.launch()
    setUpProfile(app)

    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    recordOnce(record)
    XCTAssertTrue(app.staticTexts["Didn’t catch that."].waitForExistence(timeout: 5))
    for _ in 0..<12 { recordOnce(record) }

    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    app.buttons["check.results"].tap()
    XCTAssertTrue(app.staticTexts["How the check went"].waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "“rabbit” sounded like “wabbit”"))
        .firstMatch.exists)
    let practice = app.buttons["results.practice"]
    XCTAssertEqual(practice.label, "Practice R and TH")
    practice.tap()

    XCTAssertTrue(record.waitForExistence(timeout: 5))
    recordOnce(record)
    let headline = app.staticTexts["feedback.headline"]
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    // An error with nothing named (contract v1.1): a gentle invitation, no respelling.
    XCTAssertEqual(headline.label, "Let’s try the R again.")
    app.buttons["next"].tap()
    recordOnce(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.lowercased().contains("clear"), headline.label)

    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["1 of 3 clear"].exists)  // the check’s try counts too
  }

  @MainActor
  private func setUpProfile(_ app: XCUIApplication) {
    let name = app.textFields["setup.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 10))
    name.tap()
    name.typeText("Maya\n")
    app.buttons["age.8"].tap()
    app.buttons["setup.start"].tap()
    let begin = app.buttons["check.begin"]
    XCTAssertTrue(begin.waitForExistence(timeout: 5))
    begin.tap()
  }

  /// Tap to record, tap to stop, wait until the button is ready again.
  @MainActor
  private func recordOnce(_ record: XCUIElement) {
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    wait(for: record, label: "Record")
    record.tap()
    wait(for: record, label: "Stop")
    record.tap()
    let ready = NSPredicate { _, _ in
      !record.exists || record.label == "Record"
    }
    let done = XCTNSPredicateExpectation(predicate: ready, object: nil)
    XCTWaiter().wait(for: [done], timeout: 5)
  }

  @MainActor
  private func wait(for element: XCUIElement, label: String) {
    let predicate = NSPredicate(format: "label == %@", label)
    let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
    XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed, "waiting for \(label)")
  }
}
