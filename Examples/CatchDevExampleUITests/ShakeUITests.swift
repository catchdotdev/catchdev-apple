import XCTest
import notify

/// A real shake, end to end. The test posts what Simulator's Device → Shake posts, and the
/// simulator delivers a motion event to the app through UIKit, the way a shaken phone does.
/// So these run the SDK's hook on `UIWindow` exactly as a customer's app runs it, which no
/// call from inside the app can: until these tests existed, every shake ended the host app
/// with "unrecognized selector", shake-to-report on or off, and nothing noticed.
///
/// Simulator only: on a device the notification is nobody's.
final class ShakeUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest"] + extraArgs
        app.launch()
        XCTAssertTrue(app.buttons["example.sendFeedback"].waitForExistence(timeout: 20), "Example app should launch")
        return app
    }

    private func shake() {
        notify_post("com.apple.UIKit.SimulatorShake")
    }

    func testAShakeOpensTheReporterAndTheAppKeepsRunning() {
        let app = launchApp()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertFalse(message.exists, "precondition: the reporter is closed")

        shake()

        XCTAssertTrue(message.waitForExistence(timeout: 15), "A shake should open the reporter")
        XCTAssertTrue(
            app.descendants(matching: .any)["catchdev.reporter.attachment.0"].waitForExistence(timeout: 5),
            "with a screenshot of the screen that was shaken on"
        )

        // A shake while the reporter is up opens nothing on top of it, and ends nothing.
        shake()
        app.buttons["catchdev.reporter.cancel"].tap()
        waitForDisappearance(of: message, "The reporter should close, with no second one under it")
        XCTAssertEqual(app.state, .runningForeground, "The app should still be running after two shakes")

        // And the next shake opens it again.
        shake()
        XCTAssertTrue(message.waitForExistence(timeout: 15), "A shake should open the reporter again once it was closed")
    }

    func testWithShakeToReportOffAShakeOpensNothingAndTheAppKeepsRunning() {
        let app = launchApp(extraArgs: ["-CatchDevNoShake"])
        let message = app.textViews["catchdev.reporter.message"]

        shake()

        // Long enough for the reporter, had the shake been taken, to be on screen.
        XCTAssertFalse(message.waitForExistence(timeout: 4), "With shake-to-report off, a shake must open nothing")
        XCTAssertEqual(app.state, .runningForeground, "The app should still be running after the shake")
        // The app's own way of opening the reporter is untouched.
        app.buttons["example.sendFeedback"].tap()
        XCTAssertTrue(message.waitForExistence(timeout: 10), "The app's own button should still open the reporter")
    }
}
