import XCTest

/// Opens the Add screen from Today and returns whether `marker`, an element only the Add screen has, appeared.
///
/// Two buttons share the Add label and the first is not hittable, so the hittable one is tapped, after waiting
/// up to 30 s because a slow runner can take most of a minute to settle after launch. A tap that lands while Today
/// is still settling leaves Today on screen, so the tap is checked by `marker` appearing, with one more tap only
/// while Today's Add button is still hittable and `marker` is still absent, so an Add screen that opened late is
/// not opened a second time. Shared by the Add UI tests that start from Today.
@discardableResult
func openAddScreen(
    in app: XCUIApplication, until marker: XCUIElement, file: StaticString = #filePath, line: UInt = #line
) -> Bool {
    let addCandidates = app.buttons.matching(NSPredicate(format: "label == %@", "Add food, drink, or supplement"))
    func hittableAdd() -> XCUIElement? {
        addCandidates.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable })
    }
    // A slow simulator can drop the welcome cover's Get started tap, which leaves the cover over Today.
    if !pollUntil(timeout: 10, { hittableAdd() != nil }) {
        let getStarted = app.buttons["Get started"]
        if getStarted.exists, getStarted.isHittable { getStarted.tap() }
    }
    XCTAssertTrue(
        pollUntil(timeout: 20, { hittableAdd() != nil }), "no hittable Add button on the Today screen",
        file: file, line: line)
    hittableAdd()?.tap()
    if !marker.waitForExistence(timeout: 10), !marker.exists, let add = hittableAdd() { add.tap() }
    return marker.waitForExistence(timeout: 20)
}

/// Taps `source` and returns whether `destination` appeared. A tap that lands while the screen holding `source`
/// is still being presented is dropped, so the tap waits until `source` is hittable and no longer moving, and is
/// made once more only while `source` is still hittable and `destination` is still absent.
@discardableResult
func tapToOpen(_ source: XCUIElement, until destination: XCUIElement) -> Bool {
    var lastFrame = CGRect.null
    let settled = pollUntil(timeout: 30) {
        guard source.exists, source.isHittable else { return false }
        let frame = source.frame
        defer { lastFrame = frame }
        return frame == lastFrame
    }
    guard settled else { return false }
    source.tap()
    if !destination.waitForExistence(timeout: 10), !destination.exists, source.exists, source.isHittable {
        source.tap()
    }
    return destination.waitForExistence(timeout: 20)
}

/// Polls `condition` until it holds or `timeout` seconds pass; true when it held.
func pollUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return condition()
}
