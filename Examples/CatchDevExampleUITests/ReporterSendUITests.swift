import XCTest

/// The reporter sending to the example app's in-process mock server: what was chosen in the
/// UI is what goes out, and the reporter shows the right thing when the server answers in
/// ways a real backend can't be made to on demand (a 503, an outage that ends, an answer
/// that takes a while).
///
/// What the SDK sent, and what it told the app afterwards (`onFeedbackSent`), is read from
/// the app's `catchdev.debug.*` probe labels. `RealBackendUITests` sends the same way to a
/// real backend; the wire contract field by field is in the `swift test` suite.
final class ReporterSendUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest"] + arguments
        app.launch()
        return app
    }

    private func openReporter(_ app: XCUIApplication) -> XCUIElement {
        let trigger = app.buttons["example.sendFeedback"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 60), "Example app should launch")
        trigger.tap()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), "Reporter should appear")
        return message
    }

    private func type(_ note: String, into message: XCUIElement) {
        message.tap()
        message.typeText(note)
    }

    private func tapSend(_ app: XCUIApplication) {
        app.buttons["catchdev.reporter.send"].tap()
    }

    private func waitForReportSent(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.overlay("catchdev.reporter.success").waitForExistence(timeout: 90),
                      "No success screen after Send", file: file, line: line)
    }

    // MARK: - What was chosen is what is sent

    func testTheTabSeverityAndAreaChosenAreWhatIsSent() {
        let app = launchApp()
        let message = openReporter(app)

        app.buttons["catchdev.reporter.tab.bug"].tap()
        let annoying = app.buttons["catchdev.reporter.severity.annoying"]
        XCTAssertTrue(annoying.waitForExistence(timeout: 10), "Severity should appear on the Bug tab")
        annoying.tap()
        app.buttons["catchdev.reporter.area"].tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 10), "The area picker should open")
        wheel.adjust(toPickerWheelValue: "Performance")
        app.buttons["catchdev.reporter.area.done"].tap()

        type("The list stutters", into: message)
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastType", in: app, toRead: "bug", "The Bug tab should send type=bug")
        XCTAssertEqual(app.probe("lastSeverity").label, "annoying")
        XCTAssertEqual(app.probe("lastArea").label, "Performance")
        XCTAssertEqual(app.probe("lastMessage").label, "The list stutters")
    }

    /// Severity belongs to a bug report. One picked on the Bug tab must not ride along when
    /// the user goes back to Feedback, and each tab keeps the note typed on it.
    func testEachTabKeepsItsOwnNoteAndFeedbackIsSentWithoutASeverity() {
        let app = launchApp()
        let message = openReporter(app)

        type("An idea", into: message)
        app.buttons["catchdev.reporter.tab.bug"].tap()
        let minor = app.buttons["catchdev.reporter.severity.minor"]
        XCTAssertTrue(minor.waitForExistence(timeout: 10), "Severity should appear on the Bug tab")
        XCTAssertEqual(message.value as? String ?? "", "", "The Bug tab should start with its own, empty note")
        minor.tap()
        type("A crash", into: message)

        app.buttons["catchdev.reporter.tab.feedback"].tap()
        XCTAssertTrue(wait(timeout: 10) { message.value as? String == "An idea" },
                      "Back on Feedback, the note typed there should return")
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastType", in: app, toRead: "feedback", "The Feedback tab should send type=feedback")
        XCTAssertEqual(app.probe("lastSeverity").label, "-", "Feedback should carry no severity")
        XCTAssertEqual(app.probe("lastMessage").label, "An idea")
    }

    /// The breadcrumb trail is for the app's screens. The reporter's own Area picker is not
    /// one of them.
    func testTheReportersOwnAreaPickerIsNotInTheBreadcrumbTrail() throws {
        let app = launchApp()
        let message = openReporter(app)
        app.buttons["catchdev.reporter.area"].tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 10), "The area picker should open")
        wheel.adjust(toPickerWheelValue: "Login")
        app.buttons["catchdev.reporter.area.done"].tap()

        type("Sent from Nearby", into: message)
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastArea", in: app, toRead: "Login", "The chosen area should be sent")
        XCTAssertEqual(app.probe("lastBreadcrumbs").label, "Nearby",
                       "Only the app's own screen should be in the trail")
    }

    // MARK: - The screenshot is the user's to leave out

    func testARemovedScreenshotIsNotSent() {
        let app = launchApp()
        let message = openReporter(app)
        let thumbnail = app.otherElements["catchdev.reporter.attachment.0"]
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "The screenshot should be attached by default")

        app.buttons["catchdev.reporter.attachment.remove.0"].tap()
        waitForDisappearance(of: thumbnail, "✕ should remove the screenshot")

        type("Without the screenshot", into: message)
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastAttachmentCount", in: app, toRead: "0", "A removed screenshot should not be sent")
        XCTAssertEqual(app.probe("uploadCount").label, "0", "Nothing should have been uploaded")
    }

    /// `CatchDev.isScreenshotAttachmentEnabled = false`: the reporter opens with nothing
    /// attached, and nothing is captured or uploaded behind the user's back.
    func testWithTheScreenshotSwitchedOffNothingIsAttachedOrUploaded() {
        let app = launchApp(["-CatchDevNoScreenshot"])
        let message = openReporter(app)
        XCTAssertFalse(app.otherElements["catchdev.reporter.attachment.0"].waitForExistence(timeout: 3),
                       "No screenshot should be attached when the app switched it off")
        XCTAssertFalse(app.staticTexts["catchdev.reporter.attachments.noScreenshot"].exists,
                       "Nothing failed, so the reporter has nothing to explain")

        type("No screenshot wanted", into: message)
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastAttachmentCount", in: app, toRead: "0", "The report should list no attachment")
        XCTAssertEqual(app.probe("uploadCount").label, "0", "Nothing should have been uploaded")
    }

    /// When the screen can't be captured, the reporter says so, and the report goes without a
    /// screenshot.
    func testWhenTheScreenCannotBeCapturedTheReporterSaysSoAndSendsWithoutOne() {
        let app = launchApp(["-CatchDevScreenshotFails"])
        let message = openReporter(app)
        let note = app.staticTexts["catchdev.reporter.attachments.noScreenshot"]
        XCTAssertTrue(note.waitForExistence(timeout: 10), "The reporter should say the screen couldn't be captured")
        XCTAssertEqual(note.label, "The screen couldn’t be captured, so no screenshot is attached.")
        XCTAssertFalse(app.otherElements["catchdev.reporter.attachment.0"].exists, "No screenshot is attached")

        type("Sent without a screenshot", into: message)
        tapSend(app)
        waitForReportSent(app)

        waitForProbe("lastAttachmentCount", in: app, toRead: "0", "The report should list no attachment")
        XCTAssertEqual(app.probe("uploadCount").label, "0", "Nothing should have been uploaded")
    }

    // MARK: - When the server can't take the report

    /// A 503 is not the user's problem: the report is safe in the outbox, and the reporter
    /// says so instead of showing an error.
    func testAReportTheServerCannotTakeIsSavedForLater() {
        let app = launchApp(["-CatchDevMockReportStatus", "503"])
        let message = openReporter(app)
        type("The server is having a bad day", into: message)
        tapSend(app)

        XCTAssertTrue(app.overlay("catchdev.reporter.queued").waitForExistence(timeout: 90),
                      "A report the server answered 503 to should end on the saved-for-later screen")
        XCTAssertTrue(app.staticTexts["Saved for later"].exists)
        XCTAssertTrue(
            app.staticTexts["We couldn't reach the server just now — we'll retry automatically."].exists,
            "The device is online, so the screen should blame the server, not the connection"
        )
        XCTAssertFalse(app.alerts.firstMatch.exists, "Saved for later is not an error")

        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done should close the reporter")
        XCTAssertEqual(app.probe("sentCount").label, "0", "onFeedbackSent should wait for the delivery")
    }

    /// The server refuses the report once, then recovers. Nothing sends the saved report
    /// until the user comes back to the app, and coming back is enough.
    func testASavedReportIsDeliveredWhenTheAppComesBackToTheForeground() {
        let app = launchApp(["-CatchDevMockReportStatus", "503", "-CatchDevMockRefusals", "1"])
        let message = openReporter(app)
        type("Sent on the second try", into: message)
        tapSend(app)
        XCTAssertTrue(app.overlay("catchdev.reporter.queued").waitForExistence(timeout: 90),
                      "The refused report should be saved for later")
        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done should close the reporter")
        XCTAssertEqual(app.probe("sentCount").label, "0", "Nothing should have been delivered yet")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            wait(timeout: 30) { app.state == .runningBackground || app.state == .runningBackgroundSuspended },
            "The app should go to the background"
        )
        app.activate()

        waitForProbe("lastSent", in: app, toRead: "success uitest-123", timeout: 90,
                     "Returning to the app should deliver the saved report")
        XCTAssertEqual(app.probe("sentCount").label, "1", "The report should be delivered once")
        XCTAssertEqual(app.probe("lastMessage").label, "Sent on the second try")
        XCTAssertEqual(app.probe("uploadCount").label, "1",
                       "The screenshot reached storage on the first try and should not be uploaded again")
    }

    // MARK: - Leaving while it sends

    /// The mock server keeps the report waiting for its answer until the reporter is gone, so
    /// the report is still being sent when the user leaves.
    func testSendInBackgroundClosesTheReporterAndTheReportStillArrives() {
        let app = launchApp(["-CatchDevMockHoldsReport"])
        let message = openReporter(app)
        type("Leaving while it sends", into: message)
        tapSend(app)

        let leave = app.buttons["catchdev.reporter.sending.background"]
        XCTAssertTrue(leave.waitForExistence(timeout: 30),
                      "Once the report is saved, the sending screen should offer a way out")
        XCTAssertEqual(app.probe("sentCount").label, "0", "The report should still be on its way")
        leave.tap()

        waitForDisappearance(of: message, "\"Send in background\" should close the reporter")
        XCTAssertTrue(app.buttons["example.sendFeedback"].isHittable, "The app's own screen should be back")
        waitForProbe("lastSent", in: app, toRead: "success uitest-123", timeout: 90,
                     "The report should be delivered after the reporter is closed")
        XCTAssertEqual(app.probe("sentCount").label, "1", "onFeedbackSent should fire once")
        XCTAssertEqual(app.probe("lastMessage").label, "Leaving while it sends")
    }
}
