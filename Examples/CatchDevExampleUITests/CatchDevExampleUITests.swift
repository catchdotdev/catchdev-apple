import XCTest

/// End-to-end UI tests for the redesigned CatchDev reporter, driven through the example app.
///
/// These focus on UI INTERACTIONS (does each control work and the screens flow correctly).
/// The exhaustive wire-contract verification — every field, attachment serialization, the
/// upload handshake, diagnostics exclusion — lives in the fast, deterministic Foundation
/// unit tests (`swift test`), which don't depend on the simulator's networking. The tests
/// that tap Send are in `ReporterSendUITests` (to the mock server) and `RealBackendUITests`
/// (to a real backend).
///
/// XCUITest is black-box: it opens the reporter via the app's manual-trigger button (there
/// is no public API to simulate a device shake) and relies on the app's in-process
/// `MockFeedbackServer` (under `-CatchDevUITest`). Elements are found by
/// `CatchDevReporterAccessibility` ids; what the SDK sent is read via the `catchdev.debug.*`
/// probe labels.
final class CatchDevExampleUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp(extraArgs: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest"] + extraArgs
        app.launch()
        return app
    }

    @discardableResult
    private func openReporter(_ app: XCUIApplication) -> XCUIElement {
        let trigger = app.buttons["example.sendFeedback"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 10), "Example app should launch")
        trigger.tap()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Reporter should appear")
        return message
    }

    // MARK: - Core flow
    //
    // NOTE: the end-to-end send (upload handshake → submit → every wire field → diagnostics
    // exclusion) is verified in the FAST, deterministic Foundation unit tests (`swift test`:
    // AttachmentUploaderTests, FeedbackClientTests, ReporterWireTests). A network-dependent
    // XCUITest is unreliable here because loopback networking degrades across the many app
    // launches in one simulator session — so these UI tests focus on interactions.

    func testEmptyMessageDoesNotSend() {
        let app = launchApp()
        let message = openReporter(app)
        app.buttons["catchdev.reporter.send"].tap()
        XCTAssertFalse(app.buttons["catchdev.reporter.success.done"].waitForExistence(timeout: 2))
        XCTAssertTrue(message.exists, "Reporter should stay open when the description is empty")
    }

    /// Regression (0.1.3): Send sat in a footer pinned to the bottom of the screen, so the
    /// keyboard covered it and a user had to swipe the form down before they could send.
    func testSendStaysAboveTheKeyboardWhileTyping() {
        let app = launchApp()
        let message = openReporter(app)
        message.tap()
        message.typeText("Typing a note")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5),
                      "The software keyboard should be up (is a hardware keyboard connected?)")
        let send = app.buttons["catchdev.reporter.send"]
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1,
                                 "Send is under the keyboard: \(send.frame) vs \(keyboard.frame)")
        XCTAssertTrue(send.isHittable, "Send should be tappable while the keyboard is up")
    }

    func testCancelDismissesReporter() {
        let app = launchApp()
        let message = openReporter(app)
        app.buttons["catchdev.reporter.cancel"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: message)
        wait(for: [gone], timeout: 5)
    }

    func testReporterCanReopenAfterDismiss() {
        let app = launchApp()
        let message = openReporter(app)
        app.buttons["catchdev.reporter.cancel"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: message)
        wait(for: [gone], timeout: 5)
        app.buttons["example.sendFeedback"].tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5),
                      "Reporter should reopen after a previous dismissal (latch cleared)")
    }

    /// An app that never calls `CatchDev.start` has nowhere to send a report: the reporter
    /// must not open on it and take a note it can only lose.
    func testTheReporterDoesNotOpenBeforeTheSDKIsStarted() {
        let app = launchApp(extraArgs: ["-CatchDevSkipStart"])
        let trigger = app.buttons["example.sendFeedback"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 30), "Example app should launch")
        trigger.tap()
        XCTAssertFalse(app.textViews["catchdev.reporter.message"].waitForExistence(timeout: 5),
                       "presentReporter() before start should be ignored")
        XCTAssertTrue(trigger.isHittable, "The app's own screen should be untouched")
    }

    // MARK: - Field interactions

    func testBugTabRevealsSeverity() {
        let app = launchApp()
        openReporter(app)
        // Severity is hidden on the Feedback tab, shown on the Bug tab.
        XCTAssertFalse(app.buttons["catchdev.reporter.severity.blocks"].isHittable)
        app.buttons["catchdev.reporter.tab.bug"].tap()
        let blocks = app.buttons["catchdev.reporter.severity.blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 3), "Severity should appear on the Bug tab")
        XCTAssertTrue(app.buttons["catchdev.reporter.severity.annoying"].exists)
        XCTAssertTrue(app.buttons["catchdev.reporter.severity.minor"].exists)
        blocks.tap() // selectable
    }

    func testSelectArea() {
        let app = launchApp()
        openReporter(app)
        let area = app.buttons["catchdev.reporter.area"]
        area.tap()

        // The options live on a picker wheel, so there are no per-row elements to tap:
        // spin the wheel, then commit with Done.
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 3), "The area picker sheet should open on tap")
        wheel.adjust(toPickerWheelValue: "Payments")
        app.buttons["catchdev.reporter.area.done"].tap()

        XCTAssertTrue(area.label.contains("Payments"), "Area button should reflect the choice")
    }

    func testAreaCancelKeepsThePreviousValue() {
        let app = launchApp()
        openReporter(app)
        let area = app.buttons["catchdev.reporter.area"]

        area.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "Payments")
        app.buttons["catchdev.reporter.area.done"].tap()

        // Spinning the wheel and then cancelling must NOT commit the new row.
        area.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "Performance")
        app.buttons["catchdev.reporter.area.cancel"].tap()

        XCTAssertTrue(area.label.contains("Payments"), "Cancel should leave the previous area intact")
    }

    func testAreaNoneRowClearsTheSelection() {
        let app = launchApp()
        openReporter(app)
        let area = app.buttons["catchdev.reporter.area"]

        area.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "Payments")
        app.buttons["catchdev.reporter.area.done"].tap()
        XCTAssertTrue(area.label.contains("Payments"))

        // Area is optional: the synthetic "None" row is how a wheel expresses "no selection".
        area.tap()
        app.pickerWheels.firstMatch.adjust(toPickerWheelValue: "None")
        app.buttons["catchdev.reporter.area.done"].tap()

        XCTAssertTrue(area.label.contains("Choose an area"), "None should clear the area back to the placeholder")
    }

    func testScreenshotAttachmentIsPresentByDefault() {
        let app = launchApp()
        openReporter(app)
        XCTAssertTrue(app.otherElements["catchdev.reporter.attachment.0"].waitForExistence(timeout: 3),
                      "The shake-time screenshot should be attached by default")
    }

    /// Record is off unless the app turns it on (`CatchDev.isScreenRecordingEnabled`): until
    /// someone has run it on a real iPhone, the reporter offers Screenshot and Attach.
    func testTheReporterOffersScreenshotAndAttachButNoRecordByDefault() {
        let app = launchApp()
        openReporter(app)
        XCTAssertTrue(app.buttons["catchdev.reporter.tool.screenshot"].waitForExistence(timeout: 3),
                      "Screenshot should be offered")
        XCTAssertTrue(app.buttons["catchdev.reporter.tool.attach"].exists, "Attach should be offered")
        XCTAssertFalse(app.buttons["catchdev.reporter.tool.record"].exists,
                       "Record should not be offered unless the app turns it on")
    }

    func testTheReporterOffersRecordWhenTheAppTurnsItOn() {
        let app = launchApp(extraArgs: ["-CatchDevScreenRecording"])
        openReporter(app)
        XCTAssertTrue(app.buttons["catchdev.reporter.tool.record"].waitForExistence(timeout: 3),
                      "Record should be offered when the app turns it on")
        XCTAssertTrue(app.buttons["catchdev.reporter.tool.screenshot"].exists, "beside Screenshot")
        XCTAssertTrue(app.buttons["catchdev.reporter.tool.attach"].exists, "and Attach")
    }

    /// The user decides whether the screenshot goes along: ✕ takes it off the report, and the
    /// Screenshot tool puts the same capture back (and opens it for markup, which Cancel skips).
    func testRemovingTheScreenshotAndPuttingItBackWithTheScreenshotTool() {
        let app = launchApp()
        let message = openReporter(app)
        let thumbnail = app.otherElements["catchdev.reporter.attachment.0"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "The screenshot should be attached by default")

        app.buttons["catchdev.reporter.attachment.remove.0"].tap()
        waitForDisappearance(of: thumbnail, "✕ should remove the screenshot")

        app.buttons["catchdev.reporter.tool.screenshot"].tap()
        let cancel = app.buttons["catchdev.reporter.annotate.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "The Screenshot tool should open the capture for markup")
        cancel.tap()

        XCTAssertTrue(message.waitForExistence(timeout: 10), "Cancel should return to the form")
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "The screenshot should be attached again")
    }

    func testAnnotateScreenshot() {
        let app = launchApp()
        let message = openReporter(app)
        app.buttons["catchdev.reporter.tool.screenshot"].tap()
        let done = app.buttons["catchdev.reporter.annotate.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3), "Annotate screen should appear")
        app.buttons["catchdev.reporter.annotate.box"].tap()
        // Draw a box via a coordinate drag (the canvas overlays the image element).
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
        start.press(forDuration: 0.1, thenDragTo: end)
        done.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 3), "Should return to the form after Done")
    }

    /// Done keeps the markup, and the thumbnail says the screenshot was marked up.
    func testAScreenshotMarkedUpAndKeptIsLabelledAnnotated() {
        let app = launchApp()
        let message = openReporter(app)
        let badge = app.descendants(matching: .any)["Annotated"]
        XCTAssertTrue(app.otherElements["catchdev.reporter.attachment.0"].waitForExistence(timeout: 10))
        XCTAssertFalse(badge.exists, "A screenshot nobody marked up should not say Annotated")

        app.buttons["catchdev.reporter.tool.screenshot"].tap()
        let done = app.buttons["catchdev.reporter.annotate.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "Annotate screen should appear")
        app.buttons["catchdev.reporter.annotate.box"].tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.4))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.6))
        start.press(forDuration: 0.1, thenDragTo: end)
        done.tap()

        XCTAssertTrue(message.waitForExistence(timeout: 10), "Should return to the form after Done")
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "The marked-up screenshot should say Annotated")
    }

    /// The pencil on the thumbnail is the way to mark up a screenshot that is ALREADY attached
    /// (the Screenshot tool button re-annotates the primary one). Nothing covered this before.
    func testEditButtonOnThumbnailOpensAnnotate() {
        let app = launchApp()
        let message = openReporter(app)

        let edit = app.buttons["catchdev.reporter.attachment.edit.0"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "The attached screenshot should offer an edit button")
        edit.tap()

        let done = app.buttons["catchdev.reporter.annotate.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3), "Edit should open the annotate screen")
        done.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 3), "Should return to the form after Done")
    }

    func testRecordReopensReporterWithRecordingAttachment() {
        let app = launchApp(extraArgs: ["-CatchDevScreenRecording"])
        let message = openReporter(app)
        app.buttons["catchdev.reporter.tool.record"].tap()
        let stop = app.buttons["catchdev.reporter.record.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5), "Stop-recording control should appear")
        stop.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Reporter should reopen after recording")
        // Screenshot (0) + recording (1) are both attached.
        XCTAssertTrue(app.otherElements["catchdev.reporter.attachment.1"].waitForExistence(timeout: 3),
                      "The recording should be added as a second attachment")
    }

    /// A sign-out while the screen is being recorded stops the recording, and the reporter does
    /// not come back with what was written in it. The next reporter opens empty. The app signs
    /// out (`CatchDev.reset()`) when it returns to the foreground, as an app does that finds its
    /// user's session expired.
    func testSigningOutWhileRecordingStopsItAndForgetsTheDraft() {
        let app = launchApp(extraArgs: ["-CatchDevSignOutOnReturn", "-CatchDevScreenRecording"])
        let message = openReporter(app)
        message.tap()
        message.typeText("Alice's note")
        let area = app.buttons["catchdev.reporter.area"]
        area.tap() // also puts the keyboard away, so the tools below are on screen
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 10), "The area picker should open")
        wheel.adjust(toPickerWheelValue: "Payments")
        app.buttons["catchdev.reporter.area.done"].tap()
        app.buttons["catchdev.reporter.tool.record"].tap()
        let stop = app.buttons["catchdev.reporter.record.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop-recording control should appear")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            wait(timeout: 30) { app.state == .runningBackground || app.state == .runningBackgroundSuspended },
            "The app should go to the background"
        )
        app.activate() // and signs out as it comes back

        waitForDisappearance(of: stop, "Signing out should stop the recording")
        XCTAssertFalse(message.waitForExistence(timeout: 3), "The reporter must not come back with the note")
        app.buttons["example.sendFeedback"].tap()
        XCTAssertTrue(message.waitForExistence(timeout: 10), "The reporter should open again")
        XCTAssertEqual(message.value as? String ?? "", "", "The next reporter must open empty")
        XCTAssertTrue(area.label.contains("Choose an area"), "with no area chosen")
        XCTAssertTrue(app.otherElements["catchdev.reporter.attachment.0"].exists, "with a screenshot of its own")
        XCTAssertFalse(app.otherElements["catchdev.reporter.attachment.1"].exists, "and no recording")
    }

    /// The app stays usable while its screen is recorded for a report: a tap on its own button
    /// reaches it. Until 0.1.6 the Stop control's window took every tap on the screen.
    func testTheAppCanBeUsedWhileItsScreenIsRecorded() {
        let app = launchApp(extraArgs: ["-CatchDevScreenRecording"])
        let message = openReporter(app)
        app.buttons["catchdev.reporter.tool.record"].tap()
        let stop = app.buttons["catchdev.reporter.record.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10), "Stop-recording control should appear")

        app.buttons["example.nearby.cafe"].tap()

        XCTAssertTrue(app.buttons["example.cafe.directions"].waitForExistence(timeout: 10),
                      "The tap should reach the app, which opens its next screen")
        XCTAssertTrue(stop.exists, "The recording should carry on")
        stop.tap()
        XCTAssertTrue(message.waitForExistence(timeout: 10), "Stop should bring the reporter back")
    }

    /// Regression: when recording can't start (Simulator / permission denied), the reporter
    /// must stay open with an alert — NOT dismiss and leave the host screen frozen.
    func testRecordUnavailableKeepsReporterOpenAndInteractive() {
        let app = launchApp(extraArgs: ["-CatchDevRecordingUnavailable", "-CatchDevScreenRecording"])
        let message = openReporter(app)
        app.buttons["catchdev.reporter.tool.record"].tap()
        let ok = app.alerts.buttons["OK"]
        XCTAssertTrue(ok.waitForExistence(timeout: 5), "An 'unavailable' alert should appear")
        ok.tap()
        XCTAssertTrue(message.exists, "Reporter should remain open after an unavailable recording")
        XCTAssertTrue(app.buttons["catchdev.reporter.send"].isHittable,
                      "The reporter should still be interactive (not frozen)")
    }
}
