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
    app.launchArguments = [
      "-cadence-ui-test", "-cadence-\(appearance)", "-cadence.holdToTalk", "YES",
      "-cadence-simulated-face", "-cadence-skip-gate",
    ]
    app.launch()

    XCTAssertTrue(app.buttons["setup.getStarted"].waitForExistence(timeout: 10))
    shot(app, "01-welcome", appearance)
    app.buttons["setup.getStarted"].tap()
    let name = app.textFields["setup.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Maya")
    shot(app, "02-name", appearance)
    name.typeText("\n")
    XCTAssertTrue(app.buttons["age.8"].waitForExistence(timeout: 5))
    app.buttons["age.8"].tap()
    shot(app, "03-age", appearance)
    app.buttons["setup.next"].tap()
    XCTAssertTrue(app.buttons["setup.start"].waitForExistence(timeout: 5))
    sleep(1)
    shot(app, "04-ready", appearance)
    app.buttons["setup.start"].tap()

    // The ready page was the check's intro, so it opens on the first word.
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    shot(app, "06-check-word", appearance)
    holdToRecord(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "07-check-again", appearance)
    for _ in 0..<13 { holdToRecord(record) }
    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    shot(app, "08-check-handback", appearance)
    app.buttons["check.results"].tap()

    XCTAssertTrue(app.buttons["results.practice"].waitForExistence(timeout: 5))
    shot(app, "09-check-results", appearance)
    app.swipeUp()
    shot(app, "10-check-results-scrolled", appearance)
    app.buttons["results.practice"].tap()

    XCTAssertTrue(record.waitForExistence(timeout: 5))
    shot(app, "11-practice-ready", appearance)
    // The mirror, with a simulated face (the simulator has no TrueDepth camera).
    app.buttons["Mirror"].tap()
    XCTAssertTrue(app.otherElements["mirror"].waitForExistence(timeout: 5))
    sleep(1)
    shot(app, "11b-practice-mirror", appearance)
    app.buttons["Side view"].tap()
    holdToRecord(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "12-practice-unsure", appearance)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "13-practice-clear", appearance)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(app.staticTexts["feedback.headline"].waitForExistence(timeout: 5))
    shot(app, "14-practice-not-a-match", appearance)
    app.buttons["how"].tap()
    sleep(2)
    shot(app, "15-practice-how", appearance)
    app.navigationBars.buttons["Close"].tap()

    // Finish the session.
    var steps = 0
    while !app.buttons["summary.done"].exists, steps < 40 {
      if app.buttons["next"].exists {
        app.buttons["next"].tap()
      } else if record.exists {
        holdToRecord(record)
      }
      steps += 1
    }
    XCTAssertTrue(app.buttons["summary.done"].waitForExistence(timeout: 5))
    sleep(1)
    shot(app, "16-session-summary", appearance)
    app.buttons["summary.done"].tap()

    XCTAssertTrue(app.buttons["home.practice"].waitForExistence(timeout: 5))
    shot(app, "17-today", appearance)
    app.swipeUp()
    shot(app, "18-today-scrolled", appearance)
    // Checking again from Today keeps the intro.
    app.buttons["home.recheck"].tap()
    XCTAssertTrue(app.buttons["check.begin"].waitForExistence(timeout: 5))
    shot(app, "05-check-intro", appearance)
    app.buttons["close"].tap()
    XCTAssertTrue(app.buttons["home.recheck"].waitForExistence(timeout: 5))
    app.swipeDown()

    app.tabBars.buttons["Sounds"].tap()
    // R is one of the family's sounds after the check, so it's in "Your sounds" at the top.
    XCTAssertTrue(app.buttons["yours.r"].waitForExistence(timeout: 5))
    shot(app, "19-sounds", appearance)
    app.swipeUp()
    shot(app, "19b-sounds-scrolled", appearance)
    app.swipeDown()
    app.buttons["yours.r"].tap()
    sleep(2)  // let the diagram animate in
    shot(app, "20-sound-detail", appearance)
    app.swipeUp()
    shot(app, "21-sound-detail-progress", appearance)

    app.tabBars.buttons["Progress"].tap()
    sleep(1)
    shot(app, "22-progress", appearance)
    app.swipeUp()
    shot(app, "23-progress-scrolled", appearance)

    app.tabBars.buttons["Settings"].tap()
    sleep(1)
    shot(app, "24-settings", appearance)
    app.buttons["settings.service"].tap()
    XCTAssertTrue(app.textFields["service.address"].waitForExistence(timeout: 5))
    sleep(1)
    shot(app, "24b-feedback-service", appearance)
    app.navigationBars.buttons.firstMatch.tap()
    app.swipeUp()
    sleep(1)
    shot(app, "24c-settings-scrolled", appearance)
    app.buttons["About Cadence"].tap()
    sleep(1)
    shot(app, "24d-about", appearance)
    app.navigationBars.buttons.firstMatch.tap()
    app.swipeDown()
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Voice")).firstMatch.tap()
    sleep(1)
    shot(app, "25-voice", appearance)
  }

  /// First run and the grown-up gate at the largest accessibility text size (AX5): every page
  /// must scroll rather than clip.
  @MainActor func testLargestTextSize() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "-cadence-ui-test", "-cadence-light",
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["setup.getStarted"].waitForExistence(timeout: 10))
    shot(app, "ax5-01-welcome", "light")
    app.buttons["setup.getStarted"].tap()
    let name = app.textFields["setup.name"]
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    name.tap()
    name.typeText("Maya")
    shot(app, "ax5-02-name", "light")
    name.typeText("\n")
    XCTAssertTrue(app.buttons["age.8"].waitForExistence(timeout: 5))
    shot(app, "ax5-03-age", "light")
    app.buttons["setup.next"].tap()
    XCTAssertTrue(app.buttons["setup.skip"].waitForExistence(timeout: 5))
    sleep(1)
    shot(app, "ax5-04-ready", "light")
    app.buttons["setup.skip"].tap()
    app.tabBars.buttons["Settings"].tap()
    XCTAssertTrue(app.buttons["gate.hold"].waitForExistence(timeout: 5))
    shot(app, "ax5-05-gate", "light")
    app.buttons["gate.hold"].press(forDuration: 2.6)
    XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))
    shot(app, "ax5-06-settings", "light")
  }

  /// Recording with the mirror on, the tallest practice layout: the live waveform and then
  /// the answer must sit above the microphone, never behind it.
  @MainActor func testRecordingFeedbackStaysAboveMicrophone() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "-cadence-ui-test", "-cadence-light", "-cadence.holdToTalk", "NO",
      "-cadence-simulated-face", "-CadencePracticeSound", "r", "-CadencePracticeWord", "robe",
      "-cadence-skip-gate",
    ]
    app.launch()

    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 10))
    app.buttons["Mirror"].tap()
    XCTAssertTrue(app.otherElements["mirror"].waitForExistence(timeout: 5))

    record.tap()
    let wave = app.descendants(matching: .any)["waveform"]
    XCTAssertTrue(wave.waitForExistence(timeout: 5))
    shot(app, "26-practice-recording", "light")
    XCTAssertLessThanOrEqual(wave.frame.maxY, record.frame.minY)

    record.tap()
    let headline = app.staticTexts["feedback.headline"]
    XCTAssertTrue(headline.waitForExistence(timeout: 10))
    sleep(1)
    shot(app, "27-practice-answer-mirror", "light")
    // A counted try offers Next; one that didn't count (the first canned answer) keeps the mic.
    let control = app.buttons["next"].exists ? app.buttons["next"] : record
    XCTAssertLessThanOrEqual(headline.frame.maxY, control.frame.minY)
  }

  @MainActor
  private func shot(_ app: XCUIApplication, _ name: String, _ appearance: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "\(name)-\(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
