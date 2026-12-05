import XCTest

/// First run → sound check → results → practice with feedback → Today, with positive-only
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
    app.launchArguments = ["-cadence-ui-test", "-cadence.holdToTalk", "YES"]
    app.launch()
    startCheck(app)

    // Sound check: a quiet retry, nine words, one unmatched "leaf", then leaf, rabbit, thumb.
    let record = app.buttons["record"]
    let headline = app.staticTexts["feedback.headline"]
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "Didn’t catch that.")
    for _ in 0..<9 { holdToRecord(record) }
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "I couldn’t match that to “leaf.”")
    for _ in 0..<3 { holdToRecord(record) }

    // Results: clear leads; nothing is called wrong; unsure sounds are suggested.
    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    app.buttons["check.results"].tap()
    let practice = app.buttons["results.practice"]
    XCTAssertTrue(practice.waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["results.lead"].label, "8 of 12 sounds came through clearly.")
    XCTAssertTrue(app.staticTexts["Not clear yet"].exists)
    XCTAssertFalse(app.staticTexts["Might need practice"].exists)
    XCTAssertEqual(practice.label, "Practice TH, R and L")
    // A grown-up can change the suggestion.
    let choiceL = app.buttons["results.choice.l"]
    // The last row starts under the pinned actions; scroll it into view as a person would.
    let actionsTop = practice.frame.minY
    for _ in 0..<3 where choiceL.frame.maxY > actionsTop { app.swipeUp() }
    choiceL.tap()
    XCTAssertEqual(practice.label, "Practice TH and R")
    XCTAssertTrue(
      app.buttons.containing(
        NSPredicate(format: "label CONTAINS %@", "We couldn’t hear a clear R in “rabbit” yet")
      ).firstMatch.exists)
    practice.tap()

    // Practice TH: unsure is neutral, clear is celebrated, an unmatched word blames no one.
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "I couldn’t hear a clear TH that time.")
    XCTAssertTrue(app.buttons["playback"].exists)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.lowercased().contains("clear"), headline.label)
    XCTAssertFalse(headline.label.contains("couldn’t"), headline.label)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.hasPrefix("I couldn’t match that to “"), headline.label)
    XCTAssertFalse(app.buttons["next"].exists)  // not a try: the microphone stays the main action

    // Close the session; Today shows the sound with progress out of every heard try.
    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.practice"].exists)
    XCTAssertEqual(app.buttons["sound.th"].value as? String, "1 of 3 clear")  // the check’s try counts too
    XCTAssertTrue(app.buttons["home.recheck"].label.contains("8 clear, 4 not yet"))
  }

  /// A model that returns error verdicts still works: named and unnamed errors.
  @MainActor
  func testErrorVerdictsStillWork() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test", "-cadence-ui-test-errors", "-cadence.holdToTalk", "YES"]
    app.launch()
    startCheck(app)

    let record = app.buttons["record"]
    let headline = app.staticTexts["feedback.headline"]
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "Didn’t catch that.")
    for _ in 0..<12 { holdToRecord(record) }

    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    app.buttons["check.results"].tap()
    let practice = app.buttons["results.practice"]
    XCTAssertTrue(practice.waitForExistence(timeout: 5))
    XCTAssertTrue(
      app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "“rabbit” sounded like “wabbit”"))
        .firstMatch.exists)
    XCTAssertEqual(practice.label, "Practice R and TH")
    practice.tap()

    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    // An error with nothing named (contract v1.1): a gentle invitation, no respelling.
    XCTAssertEqual(headline.label, "Let’s try the R again.")
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.lowercased().contains("clear"), headline.label)

    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["sound.r"].value as? String, "1 of 3 clear")  // the check’s try counts too
  }

  /// A press too short to be a word asks the child to keep holding and never counts.
  @MainActor
  func testShortPressAsksToHold() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test", "-cadence.holdToTalk", "YES"]
    app.launch()
    startCheck(app)
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    record.tap()
    XCTAssertTrue(app.staticTexts["Keep holding while you talk"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["1 of 12"].exists || app.otherElements["Word 1 of 12"].exists
      || app.staticTexts["Word 1 of 12"].exists)
  }

  @MainActor
  private func startCheck(_ app: XCUIApplication) {
    app.completeOnboarding(name: "Maya", age: 8, startCheck: true)
    let begin = app.buttons["check.begin"]
    XCTAssertTrue(begin.waitForExistence(timeout: 5))
    begin.tap()
  }
}
