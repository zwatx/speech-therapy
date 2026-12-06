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
    app.launchArguments = ["-cadence-ui-test", "-cadence.holdToTalk", "YES", "-cadence-skip-gate"]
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
    XCTAssertEqual(headline.label, "Hmm, I didn’t hear “leaf”.")
    for _ in 0..<3 { holdToRecord(record) }

    // Results: clear leads; nothing is called wrong; unsure sounds are suggested.
    XCTAssertTrue(app.buttons["check.results"].waitForExistence(timeout: 5))
    app.buttons["check.results"].tap()
    let practice = app.buttons["results.practice"]
    XCTAssertTrue(practice.waitForExistence(timeout: 5))
    XCTAssertEqual(app.staticTexts["results.lead"].label, "8 sounds came through clearly.")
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
        NSPredicate(format: "label CONTAINS %@", "In “rabbit”")
      ).firstMatch.exists)
    practice.tap()

    // Practice TH: unsure is neutral, clear is celebrated, an unmatched word blames no one.
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertEqual(headline.label, "Not clear yet.")
    XCTAssertTrue(app.buttons["playback"].exists)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(clearLines("TH").contains(headline.label), headline.label)
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(headline.label.hasPrefix("Hmm, I didn’t hear “"), headline.label)
    XCTAssertFalse(app.buttons["next"].exists)  // not a try: the microphone stays the main action

    // Close the session; Today shows the sound with progress out of every heard try.
    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["home.practice"].exists)
    XCTAssertEqual(app.buttons["sound.th"].value as? String, "1 clear")
    XCTAssertTrue(app.buttons["home.recheck"].label.contains("8 clear, 4 not yet"))

    // Checking again from Today still starts with the intro.
    app.buttons["home.recheck"].tap()
    XCTAssertTrue(app.buttons["check.begin"].waitForExistence(timeout: 5))
  }

  /// A model that returns error verdicts still works: named and unnamed errors.
  @MainActor
  func testErrorVerdictsStillWork() throws {
    let app = XCUIApplication()
    app.launchArguments = [
      "-cadence-ui-test", "-cadence-ui-test-errors", "-cadence.holdToTalk", "YES", "-cadence-skip-gate",
    ]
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
    // An error verdict lists the word, never what it sounded like.
    XCTAssertTrue(
      app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "In “rabbit”")).firstMatch.exists)
    XCTAssertFalse(
      app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "sounded like")).firstMatch
        .exists)
    XCTAssertEqual(practice.label, "Practice R and TH")
    practice.tap()

    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    // An error verdict: neutral words and the sound's placement tip, nothing named.
    XCTAssertEqual(headline.label, "Let’s try the R again.")
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Pull your tongue back"))
        .firstMatch.exists)
    for phrase in ["sounded like", "came out", "more like"] {
      XCTAssertFalse(
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", phrase)).firstMatch
          .exists, phrase)
    }
    app.buttons["next"].tap()
    holdToRecord(record)
    XCTAssertTrue(headline.waitForExistence(timeout: 5))
    XCTAssertTrue(clearLines("R").contains(headline.label), headline.label)

    app.buttons["close"].tap()
    XCTAssertTrue(app.staticTexts["Hi, Maya"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["sound.r"].value as? String, "1 clear")
  }

  /// A press too short to be a word asks the child to keep holding and never counts.
  @MainActor
  func testShortPressAsksToHold() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-cadence-ui-test", "-cadence.holdToTalk", "YES", "-cadence-skip-gate"]
    app.launch()
    startCheck(app)
    let record = app.buttons["record"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    record.tap()
    XCTAssertTrue(app.staticTexts["Keep holding while you talk"].waitForExistence(timeout: 5))
    // The word number is in the progress dashes' VoiceOver label only.
    XCTAssertEqual(app.descendants(matching: .any)["check.progress"].label, "Word 1 of 12")
    XCTAssertFalse(app.staticTexts["1 of 12"].exists)
  }

  /// Settings sit behind the grown-up gate: a tap does nothing, a two-second hold opens them,
  /// and erasing asks again. Light and dark, with screenshots of the gate.
  @MainActor
  func testSettingsNeedAGrownUp() throws {
    for appearance in ["light", "dark"] {
      let app = XCUIApplication()
      app.launchArguments = ["-cadence-ui-test", "-cadence-\(appearance)"]  // no -cadence-skip-gate
      app.launch()
      app.completeOnboarding(name: "Maya", age: 8, startCheck: false)
      app.tabBars.buttons["Settings"].tap()

      let hold = app.buttons["gate.hold"]
      XCTAssertTrue(hold.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["For grown-ups"].exists)
      XCTAssertFalse(app.buttons["settings.profile"].exists)
      shot(app, "gate-settings-\(appearance)")
      // A tap, or a hold that's too short, keeps Settings closed.
      hold.tap()
      hold.press(forDuration: 0.8)
      XCTAssertFalse(app.buttons["settings.profile"].waitForExistence(timeout: 1))

      hold.press(forDuration: 2.6)
      XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["settings.service"].exists)
      XCTAssertTrue(app.staticTexts["settings.version"].label.hasPrefix("Cadence 1.0.0 ("))
      shot(app, "settings-\(appearance)")
      // Other tabs don't lock it again.
      app.tabBars.buttons["Today"].tap()
      app.tabBars.buttons["Settings"].tap()
      XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))

      // Erasing asks again, in a sheet that can be cancelled.
      let erase = app.buttons["settings.erase"]
      for _ in 0..<4 where !erase.isHittable { app.swipeUp() }
      erase.tap()
      let sheetHold = app.buttons["gate.hold"]
      XCTAssertTrue(sheetHold.waitForExistence(timeout: 5))
      shot(app, "gate-erase-\(appearance)")
      app.buttons["gate.cancel"].tap()
      XCTAssertFalse(app.buttons["Erase everything"].waitForExistence(timeout: 1))
      erase.tap()
      XCTAssertTrue(sheetHold.waitForExistence(timeout: 5))
      sheetHold.press(forDuration: 2.6)
      XCTAssertTrue(app.buttons["Erase everything"].waitForExistence(timeout: 5))
      app.terminate()
    }
  }

  @MainActor
  private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// From setup, the sound check opens on the first word: the ready page was its intro.
  @MainActor
  private func startCheck(_ app: XCUIApplication) {
    app.completeOnboarding(name: "Maya", age: 8, startCheck: true)
    XCTAssertTrue(app.buttons["record"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["check.begin"].exists)
  }

  /// The headlines for a clear try, in rotation.
  private func clearLines(_ name: String) -> [String] {
    ["Nice one!", "Yes! A clear \(name).", "That \(name) was clear!"]
  }
}
