import XCTest

/// Walks a whole pilot visit with synthetic audio and saves a screenshot of each screen.
/// Set TEST_RUNNER_PILOT_SCREENS_DIR to write PNGs to a folder; they are also attached to
/// the test result.
final class PilotWalkTests: XCTestCase {
  override func setUp() { continueAfterFailure = false }

  @MainActor func testWholeVisitLight() throws {
    let app = launch(["-pilot-share-ok"])
    setUpVisit(app, code: "P-7F3K", shots: "light")

    // Mic check.
    app.buttons["mic.check"].tap()
    XCTAssertTrue(app.buttons["mic.start"].waitForExistence(timeout: 8))
    shot(app, "05-mic-check-ok", "light")
    app.buttons["mic.start"].tap()

    // Word 1: ready, one kept take, one re-asked take, then the rest.
    XCTAssertTrue(app.buttons["session.record"].waitForExistence(timeout: 5))
    shot(app, "06-word-ready", "light")
    record(app)
    shot(app, "07-word-after-try", "light")
    record(app)
    XCTAssertTrue(app.staticTexts["session.hint"].waitForExistence(timeout: 3))
    shot(app, "08-word-reask", "light")
    while !app.buttons["session.next"].exists { record(app) }
    shot(app, "09-word-done", "light")
    app.buttons["session.next"].tap()

    // Word 2: the adult menu, then the child doesn't want it.
    app.buttons["session.adult"].tap()
    XCTAssertTrue(app.buttons["Child doesn't want this word"].waitForExistence(timeout: 3))
    shot(app, "10-adult-menu", "light")
    app.buttons["Child doesn't want this word"].tap()
    app.buttons["The child wants to continue"].tap()

    // Words 3 and 4.
    for _ in 0..<2 {
      while !app.buttons["session.next"].exists { record(app) }
      app.buttons["session.next"].tap()
    }

    // The four checks.
    XCTAssertTrue(app.staticTexts["Different word"].waitForExistence(timeout: 3))
    shot(app, "11-check-wrong-word", "light")
    for name in ["12-check-wrong-word-2", "13-check-quiet-room", "14-check-clap"] {
      record(app)
      XCTAssertTrue(app.buttons["session.next"].waitForExistence(timeout: 3))
      app.buttons["session.next"].tap()
      shot(app, name, "light")
    }
    record(app)
    app.buttons["session.next"].tap()

    // Bonus words, one try each.
    XCTAssertTrue(app.staticTexts["Bonus word 1 of 4"].waitForExistence(timeout: 3))
    shot(app, "15-bonus-word", "light")
    for _ in 0..<4 {
      record(app)
      app.buttons["session.next"].tap()
    }

    // Finish, notes, export, delete.
    XCTAssertTrue(app.buttons["finish.export"].waitForExistence(timeout: 5))
    shot(app, "16-finish", "light")
    let notes = app.textFields["finish.notes"]
    notes.tap()
    notes.typeText("Dog barked during word 3")
    app.staticTexts["Notes"].tap()
    app.buttons["finish.export"].tap()
    XCTAssertTrue(app.buttons["finish.delete"].waitForExistence(timeout: 10))
    shot(app, "17-exported", "light")
    app.buttons["finish.delete"].tap()
    XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 3))
    shot(app, "18-delete-confirm", "light")
    app.buttons["Delete"].tap()
    XCTAssertTrue(app.staticTexts["Settings"].waitForExistence(timeout: 5) || app.navigationBars["Settings"].exists)
  }

  /// Ends early, saves for later, and shows the start screen and the real share sheet.
  @MainActor func testEndEarlyResumeAndShareSheet() throws {
    let app = launch([])
    setUpVisit(app, code: "P-2HJK", shots: nil)
    app.buttons["assent.yes"].tap()
    XCTAssertTrue(app.buttons["mic.check"].waitForExistence(timeout: 5))
    app.buttons["mic.check"].tap()
    XCTAssertTrue(app.buttons["mic.start"].waitForExistence(timeout: 8))
    app.buttons["mic.start"].tap()
    record(app)
    app.buttons["session.adult"].tap()
    app.buttons["End the visit…"].tap()
    XCTAssertTrue(app.buttons["End the visit"].waitForExistence(timeout: 3))
    shot(app, "20-end-confirm", "light")
    app.buttons["End the visit"].tap()
    XCTAssertTrue(app.buttons["finish.export"].waitForExistence(timeout: 5))
    shot(app, "21-ended-early", "light")
    app.buttons["finish.export"].tap()
    sleep(2)
    shot(app, "22-share-sheet", "light")
  }

  @MainActor func testChildSaysNo() throws {
    let app = launch(["-pilot-share-ok"])
    setUpVisit(app, code: "P-9WXY", shots: nil)
    // setUpVisit stops at the assent screen when shots is nil.
    app.buttons["assent.no"].tap()
    XCTAssertTrue(app.buttons["Record no and finish"].waitForExistence(timeout: 3))
    shot(app, "23-assent-no-confirm", "light")
    app.buttons["Record no and finish"].tap()
    XCTAssertTrue(app.buttons["finish.export"].waitForExistence(timeout: 5))
    shot(app, "24-child-said-no", "light")
  }

  @MainActor func testDarkAndLargeText() throws {
    let app = launch(["-pilot-dark", "-pilot-share-ok"])
    setUpVisit(app, code: "P-7F3K", shots: "dark")
    app.buttons["mic.check"].tap()
    XCTAssertTrue(app.buttons["mic.start"].waitForExistence(timeout: 8))
    shot(app, "05-mic-check-ok", "dark")
    app.buttons["mic.start"].tap()
    XCTAssertTrue(app.buttons["session.record"].waitForExistence(timeout: 5))
    shot(app, "06-word-ready", "dark")
    record(app)
    shot(app, "07-word-after-try", "dark")
    app.buttons["session.adult"].tap()
    app.buttons["End the visit…"].tap()
    XCTAssertTrue(app.buttons["End the visit"].waitForExistence(timeout: 3))
    app.buttons["End the visit"].tap()
    XCTAssertTrue(app.buttons["finish.export"].waitForExistence(timeout: 5))
    shot(app, "16-finish", "dark")
    app.terminate()

    let large = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
    setUpVisit(large, code: "P-7F3K", shots: "a11y-xl")
    large.buttons["mic.check"].tap()
    XCTAssertTrue(large.buttons["mic.start"].waitForExistence(timeout: 8))
    large.buttons["mic.start"].tap()
    XCTAssertTrue(large.buttons["session.record"].waitForExistence(timeout: 5))
    shot(large, "06-word-ready", "a11y-xl")
  }

  // MARK: Helpers

  @MainActor private func launch(_ extra: [String]) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-pilot-demo"] + extra
    app.launch()
    return app
  }

  /// Start → setup → consent → assent, with screenshots when `shots` is set. With `shots`
  /// nil it stops on the assent screen.
  @MainActor private func setUpVisit(_ app: XCUIApplication, code: String, shots: String?) {
    XCTAssertTrue(app.buttons["start.new"].waitForExistence(timeout: 10))
    if let shots { shot(app, "01-start", shots) }
    app.buttons["start.new"].tap()
    let field = app.textFields["setup.code"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(code + "\n")  // Done dismisses the keyboard
    app.buttons["9"].tap()
    if let shots { shot(app, "02-setup", shots) }
    app.buttons["setup.continue"].tap()
    XCTAssertTrue(app.buttons["consent.agree"].waitForExistence(timeout: 5))
    if let shots { shot(app, "03-consent", shots) }
    app.buttons["consent.agree"].tap()
    XCTAssertTrue(app.buttons["assent.yes"].waitForExistence(timeout: 5))
    guard let shots else { return }
    shot(app, "04-assent", shots)
    app.buttons["assent.yes"].tap()
    XCTAssertTrue(app.buttons["mic.check"].waitForExistence(timeout: 5))
  }

  /// Taps record and waits until the take has been saved.
  @MainActor private func record(_ app: XCUIApplication) {
    let button = app.buttons["session.record"]
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    button.tap()
    _ = app.buttons["Cancel recording"].waitForExistence(timeout: 3)
    let done = NSPredicate(format: "exists == false")
    wait(for: [expectation(for: done, evaluatedWith: app.buttons["Cancel recording"])], timeout: 10)
    _ = app.buttons["session.record"].waitForExistence(timeout: 0.5) || app.buttons["session.next"].waitForExistence(timeout: 2)
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String, _ appearance: String) {
    usleep(600_000)  // let press highlights and transitions settle
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = "\(name)-\(appearance)"
    attachment.lifetime = .keepAlways
    add(attachment)
    if let dir = ProcessInfo.processInfo.environment["PILOT_SCREENS_DIR"] {
      let url = URL(fileURLWithPath: dir).appending(path: "\(name)-\(appearance).png")
      try? screenshot.pngRepresentation.write(to: url)
    }
  }
}
