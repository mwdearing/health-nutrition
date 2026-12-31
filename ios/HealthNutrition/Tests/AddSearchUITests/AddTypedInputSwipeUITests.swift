import XCTest

/// A typed Add entry must not be lost to an edge swipe-back. The test types a name into the details
/// form, drags from the left screen edge, and then checks that either the discard question is up or the
/// form is still on screen with its typed text.
final class AddTypedInputSwipeUITests: XCTestCase {
    /// Ends the app after each test so a leftover app cannot carry its typed state into the next run.
    override func tearDownWithError() throws {
        XCUIApplication().terminate()
        try super.tearDownWithError()
    }

    func testEdgeSwipeBackKeepsTypedDetailsOrAsksFirst() throws {
        let app = XCUIApplication()
        app.launch()

        let getStarted = app.buttons["Get started"]
        if getStarted.waitForExistence(timeout: 5) { getStarted.tap() }

        let addCandidates = app.buttons.matching(NSPredicate(format: "label == %@", "Add food, drink, or supplement"))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !addCandidates.allElementsBoundByIndex.contains(where: { $0.exists && $0.isHittable }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let add = addCandidates.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
        XCTAssertNotNil(add, "no hittable Add button on Today")
        add?.tap()

        let typeIt = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Type it in")).firstMatch
        XCTAssertTrue(typeIt.waitForExistence(timeout: 10), "the Type it in tile is not on Add")
        typeIt.tap()

        // Wait for the details screen itself before looking for its field, so a slow push is not read as a missing field.
        XCTAssertTrue(app.navigationBars["Log entry"].waitForExistence(timeout: 20), "the details screen did not open")
        let name = app.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 20), "the details form has no name field")
        name.tap()
        name.typeText("Oat")

        // Drag from the left edge to the middle: the edge swipe-back gesture.
        assertOneLeadingControl(app, bar: "Log entry")
        // Put the keyboard away first: a tap on the form background dismisses it, and the edge drag only pops
        // when no keyboard is up. Return is the fallback for a text keyboard that a background tap leaves up.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        if app.keyboards.buttons["Return"].firstMatch.exists { app.keyboards.buttons["Return"].firstMatch.tap() }
        // The swipe must not run against a keyboard: wait for it to be gone, and fail the test if it is not.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "the keyboard did not go away before the swipe")
        }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)

        // Wait for the outcome, not a fixed time: either the discard question shows, or the screen has left the form.
        let discard = app.buttons["Discard"]
        let bar = app.navigationBars["Log entry"]
        let outcomeDeadline = Date().addingTimeInterval(5)
        while Date() < outcomeDeadline, !discard.exists, bar.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        // Positive check: the question is up, or the form is still there with its typed text intact.
        let askedFirst = discard.exists
        let stillThere = bar.exists && app.textFields.firstMatch.value as? String == "Oat"
        XCTAssertTrue(askedFirst || stillThere,
                      "the edge swipe popped the details form and lost the typed name without asking")

        // The question itself shows the drag was recognized, and its dialog would block the steps below.
        if askedFirst { return }

        // A drag that was not recognized also leaves the form up, so prove the same drag works here: with the typed
        // name erased the form is clean, and the drag must pop it (one redrag, as in the clean-form test).
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        if app.keyboards.buttons["Return"].firstMatch.exists { app.keyboards.buttons["Return"].firstMatch.tap() }
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "the keyboard did not go away before the proof swipe")
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        if !bar.waitForNonExistence(timeout: 3) {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(bar.waitForNonExistence(timeout: 10), "the drag never pops this form, so it proved nothing above")
    }

    /// The gate must switch off only while there is typed input: on a clean details form the edge drag
    /// still pops back to Add, so the gesture is known to work again once the form is clean.
    func testEdgeSwipeBackStillWorksOnACleanDetailsForm() throws {
        let app = XCUIApplication()
        app.launch()

        let getStarted = app.buttons["Get started"]
        if getStarted.waitForExistence(timeout: 5) { getStarted.tap() }

        let addCandidates = app.buttons.matching(NSPredicate(format: "label == %@", "Add food, drink, or supplement"))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, !addCandidates.allElementsBoundByIndex.contains(where: { $0.exists && $0.isHittable }) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        addCandidates.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })?.tap()

        let typeIt = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Type it in")).firstMatch
        XCTAssertTrue(typeIt.waitForExistence(timeout: 10), "the Type it in tile is not on Add")
        typeIt.tap()

        XCTAssertTrue(app.navigationBars["Log entry"].waitForExistence(timeout: 10), "the details form did not open")
        // The push animation must finish before the drag: a drag that starts while the form is still sliding in
        // does not pop it. Wait until the form's own Back button is hittable, then let the transition settle.
        let formBack = app.navigationBars["Log entry"].buttons["BackButton"]
        let settle = Date().addingTimeInterval(10)
        while Date() < settle, !(formBack.exists && formBack.isHittable) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        // Fail with the reason, not by dragging anyway: a drag on a form whose Back never became hittable says nothing (#866).
        guard formBack.exists && formBack.isHittable else {
            XCTFail("the details form's Back button never became hittable, so the edge drag was not attempted. Element tree: \(app.debugDescription)")
            return
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        // A slow drag: XCTest's synthetic left-edge drag is sometimes not recognized as an edge pan at higher speeds.
        // Measured on CI with the gesture enabled (#1457): 7 of 32 fast drags and 2 of 12 default ones were missed,
        // and 0 of 12 slow ones.
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)

        // The pop itself: back on Add, the Type it in tile is on screen again.
        let typeItAgain = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Type it in")).firstMatch
        // A form still on screen after the first drag gets one more identical drag. If the gate were wrongly switching
        // the gesture off, both drags would fail and so would this test.
        if !typeItAgain.waitForExistence(timeout: 3), app.navigationBars["Log entry"].exists {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        }
        if !typeItAgain.waitForExistence(timeout: 10) {
            XCTFail("a clean details form did not pop back to Add on an edge swipe. Element tree: \(app.debugDescription)")
        }
    }
}

/// Once a form is pushed, its own navigation bar shows exactly one leading control, Back or Cancel.
private func assertOneLeadingControl(_ app: XCUIApplication, bar: String, file: StaticString = #filePath, line: UInt = #line) {
    let navBar = app.navigationBars[bar]
    XCTAssertTrue(navBar.waitForExistence(timeout: 10), "\(bar) bar is missing", file: file, line: line)
    let leading = navBar.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Back", "Cancel"))
    XCTAssertEqual(leading.count, 1, "\(bar) shows \(leading.count) leading controls, expected one", file: file, line: line)
}
