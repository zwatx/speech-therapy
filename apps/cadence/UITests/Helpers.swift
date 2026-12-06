import XCTest

extension XCUIApplication {
  /// Walks the first-run pages: welcome, name (optional), age, then the sound check (whose
  /// intro is the last setup page, so it opens on the first word) or the Sounds tab.
  @MainActor
  func completeOnboarding(name: String?, age: Int, startCheck: Bool) {
    let getStarted = buttons["setup.getStarted"]
    XCTAssertTrue(getStarted.waitForExistence(timeout: 10))
    getStarted.tap()
    let field = textFields["setup.name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    if let name {
      field.tap()
      field.typeText("\(name)\n")  // Return moves on to the age page.
    } else {
      buttons["setup.next"].tap()
    }
    let ageButton = buttons["age.\(age)"]
    XCTAssertTrue(ageButton.waitForExistence(timeout: 5))
    ageButton.tap()
    buttons["setup.next"].tap()
    let next = buttons[startCheck ? "setup.start" : "setup.skip"]
    XCTAssertTrue(next.waitForExistence(timeout: 5))
    next.tap()
  }
}

/// Hold the microphone, let go, and wait until it's ready again (or gone).
@MainActor
func holdToRecord(_ record: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
  XCTAssertTrue(record.waitForExistence(timeout: 5), file: file, line: line)
  waitForLabel(record, "Record", file: file, line: line)
  record.press(forDuration: 0.8)
  let ready = NSPredicate { _, _ in !record.exists || record.label == "Record" }
  XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 5)
}

@MainActor
func waitForLabel(
  _ element: XCUIElement, _ label: String, timeout: TimeInterval = 5,
  file: StaticString = #filePath, line: UInt = #line
) {
  let expectation = XCTNSPredicateExpectation(
    predicate: NSPredicate(format: "label == %@", label), object: element)
  XCTAssertEqual(
    XCTWaiter().wait(for: [expectation], timeout: timeout), .completed, "waiting for \(label)",
    file: file, line: line)
}
