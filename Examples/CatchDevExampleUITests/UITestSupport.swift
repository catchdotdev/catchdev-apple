import XCTest
import notify

/// What the UI test classes share: reading the example app's debug probe, and waiting on a
/// condition instead of a fixed time (the simulator is slow when the machine is busy).
extension XCUIApplication {
    /// One of the app's `catchdev.debug.*` labels (see `DebugProbeView`): what the mock server
    /// received, or what `CatchDev.onFeedbackSent` told the app.
    func probe(_ name: String) -> XCUIElement {
        staticTexts["catchdev.debug.\(name)"]
    }

    /// The reporter's success or saved-for-later screen, by its accessibility id.
    func overlay(_ identifier: String) -> XCUIElement {
        descendants(matching: .any)[identifier]
    }
}

extension XCTestCase {
    /// Shake the simulator, as Simulator's Device → Shake does. (On a device, nobody listens.)
    func shake() {
        notify_post("com.apple.UIKit.SimulatorShake")
    }

    /// Wait until `condition` holds; `false` if it still doesn't after `timeout`.
    @discardableResult
    func wait(timeout: TimeInterval, until condition: @escaping () -> Bool) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: nil
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Wait for `element` to leave the screen.
    func waitForDisappearance(
        of element: XCUIElement, timeout: TimeInterval = 15, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(wait(timeout: timeout) { !element.exists }, message, file: file, line: line)
    }

    /// Wait for a probe label to read `expected`, and say what it read if it never does.
    func waitForProbe(
        _ name: String, in app: XCUIApplication, toRead expected: String, timeout: TimeInterval = 30,
        _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let label = app.probe(name)
        let matched = wait(timeout: timeout) { label.exists && label.label == expected }
        XCTAssertTrue(
            matched, "\(message) (\(name) reads \"\(label.exists ? label.label : "nothing")\", expected \"\(expected)\")",
            file: file, line: line
        )
    }
}
