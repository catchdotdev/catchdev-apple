import XCTest

/// What the tests against a real Catch backend share.
///
/// They are skipped unless the test runner is given a backend. xcodebuild passes any
/// `TEST_RUNNER_<NAME>` variable to the runner as `<NAME>`, so run them with
/// `TEST_RUNNER_CATCH_E2E_ENDPOINT`, `TEST_RUNNER_CATCH_E2E_KEY` and optionally
/// `TEST_RUNNER_CATCH_E2E_RUN` set. The monorepo's SDK e2e job does that against a local
/// backend, then checks what the backend stored.
///
/// Each test names its own run, `<CATCH_E2E_RUN>-<name>`, in the report's message and
/// metadata, so the job can find each test's report on its own. No name is part of another
/// (the job looks for a report whose message contains the run).
///
/// What the job checks for a test is the `// check:` line above it: `<run>` stands for
/// `CATCH_E2E_RUN` and `<sdk version>` for `SDKInfo.version`. The monorepo's
/// `scripts/sdk-e2e.sh checks` reads the lines from this file and runs them.
class RealBackendTestCase: XCTestCase {
    private struct Backend {
        let endpoint: String
        let key: String
        /// The id every test's own run starts with.
        let baseRun: String
    }

    /// One per test, so a test without `CATCH_E2E_RUN` still uses one id throughout.
    private lazy var fallbackRun = UUID().uuidString

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func backend() throws -> Backend {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["CATCH_E2E_ENDPOINT"], !endpoint.isEmpty,
              let key = environment["CATCH_E2E_KEY"], !key.isEmpty else {
            throw XCTSkip("No backend given: set TEST_RUNNER_CATCH_E2E_ENDPOINT and TEST_RUNNER_CATCH_E2E_KEY")
        }
        let run = environment["CATCH_E2E_RUN"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackRun
        return Backend(endpoint: endpoint, key: key, baseRun: run)
    }

    /// This test's run: `<CATCH_E2E_RUN>-<name>`.
    func run(named name: String) throws -> String {
        "\(try backend().baseRun)-\(name)"
    }

    /// Launch the example app pointed at the backend. `key` replaces the backend's own access
    /// key (a test of what a wrong one does).
    func launchApp(run: String, key: String? = nil, arguments: [String] = []) throws -> XCUIApplication {
        let backend = try backend()
        let app = XCUIApplication()
        // Keeps the sending spinner still (an endless animation stalls XCUITest snapshots);
        // the backend in the environment replaces the mock server.
        app.launchArguments += ["-CatchDevUITest"] + arguments
        app.launchEnvironment["CATCH_E2E_ENDPOINT"] = backend.endpoint
        app.launchEnvironment["CATCH_E2E_KEY"] = key ?? backend.key
        app.launchEnvironment["CATCH_E2E_RUN"] = run
        app.launch()
        return app
    }

    /// Tap the app's manual trigger and wait for the reporter; returns its description field.
    func openReporter(_ app: XCUIApplication, trigger: String = "example.sendFeedback") -> XCUIElement {
        let button = app.buttons[trigger]
        XCTAssertTrue(button.waitForExistence(timeout: 60), "Example app should launch")
        button.tap()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), "Reporter should appear")
        return message
    }

    /// Tap Send the way a person does, without dismissing the keyboard first.
    func tapSendAboveTheKeyboard(_ app: XCUIApplication) {
        let send = app.buttons["catchdev.reporter.send"]
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1,
                                     "Send is under the keyboard: \(send.frame) vs \(keyboard.frame)")
        }
        send.tap()
    }

    /// Wait for the "Report sent" screen and return the report id it shows.
    func waitForReportSent(_ app: XCUIApplication) -> String {
        XCTAssertTrue(app.overlay("catchdev.reporter.success").waitForExistence(timeout: 120),
                      "No success screen after Send")
        XCTAssertTrue(app.staticTexts["Report sent"].waitForExistence(timeout: 5),
                      "Expected \"Report sent\", not \"Saved for later\" (the backend didn't take it)")
        // The backend's ids are UUIDs; nothing else on the screen is one.
        let uuid = "[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"
        let shown = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", uuid)).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 5), "The success screen should show the report's id")
        return shown.label
    }
}

/// Sends reports through the real reporter to a real Catch backend, the way a person would:
/// type a note, then tap Send with the keyboard still up. Every test here needs the backend
/// up; `RealBackendOfflineQueueUITests` is the one that needs it down.
final class RealBackendUITests: RealBackendTestCase {

    /// The report an app sends with nothing switched on: a note and the automatic screenshot,
    /// from the Nearby screen.
    // check: ios <run>-default <sdk version> type=feedback screenName=Nearby attachments=1 kind.screenshot=1 severity=- area=- email=- traceId~="^[0-9a-f]{32}$"
    func testSendsAReportToARealBackend() throws {
        let run = try run(named: "default")
        let app = try launchApp(run: run)

        let message = openReporter(app)
        message.tap()
        message.typeText("SDK e2e \(run): a report from the iOS example app")
        tapSendAboveTheKeyboard(app)
        let id = waitForReportSent(app)

        // Done closes the reporter, and the app is told once, with the id the user was shown.
        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done on the success screen should close the reporter")
        XCTAssertTrue(app.buttons["example.sendFeedback"].isHittable, "The app's own screen should be back")
        waitForProbe("lastSent", in: app, toRead: "success \(id)",
                     "onFeedbackSent should report success with the id the success screen showed")
        XCTAssertEqual(app.probe("sentCount").label, "1", "onFeedbackSent should fire once per report")
    }

    /// A bug report with everything a person can add in the reporter: a severity, an area and
    /// a contact email.
    // check: ios <run>-bug <sdk version> type=bug severity=blocks area=Payments email=ios-e2e@example.test screenName=Nearby traceId~="^[0-9a-f]{32}$"
    func testSendsABugReportWithSeverityAreaAndContactEmail() throws {
        let run = try run(named: "bug")
        // The contact field is off unless the app turns it on.
        let app = try launchApp(run: run, arguments: ["-CatchDevContactField"])

        let message = openReporter(app)
        app.buttons["catchdev.reporter.tab.bug"].tap()
        let blocks = app.buttons["catchdev.reporter.severity.blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 10), "Severity should appear on the Bug tab")
        blocks.tap()

        let area = app.buttons["catchdev.reporter.area"]
        area.tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 10), "The area picker should open")
        wheel.adjust(toPickerWheelValue: "Payments")
        app.buttons["catchdev.reporter.area.done"].tap()
        XCTAssertTrue(wait(timeout: 10) { area.label.contains("Payments") }, "Area should show the choice")

        message.tap()
        message.typeText("SDK e2e \(run): a bug report with a severity, an area and a contact email")
        let contact = app.textFields["catchdev.reporter.contact"]
        XCTAssertTrue(contact.exists, "The contact field should be shown once the app enables it")
        contact.tap()
        contact.typeText("ios-e2e@example.test")

        tapSendAboveTheKeyboard(app)
        _ = waitForReportSent(app)
        XCTAssertTrue(app.staticTexts["Thanks — the team can see exactly what happened."].exists,
                      "The success screen should thank the user for a bug report")
    }

    /// The key is the placeholder from the docs, which the backend does not know. It answers
    /// 401 and the reporter says so in the words the docs quote. Nothing is stored.
    // check: absent <run>-wrong-key
    func testAnAccessKeyTheBackendDoesNotKnowShowsWhyAndKeepsTheReporterOpen() throws {
        let run = try run(named: "wrong-key")
        let app = try launchApp(run: run, key: "ck_your_key")
        let note = "SDK e2e \(run): sent with a key the backend does not know"

        let message = openReporter(app)
        message.tap()
        message.typeText(note)
        tapSendAboveTheKeyboard(app)

        let alert = app.alerts["Couldn’t send report"]
        XCTAssertTrue(alert.waitForExistence(timeout: 120), "A rejected key should end in the \"Couldn’t send report\" alert")
        XCTAssertTrue(
            alert.staticTexts["Feedback isn’t set up correctly for this app. Please contact the developer."].exists,
            "The alert should say the app is set up wrong, not that the network failed"
        )
        alert.buttons["OK"].tap()
        waitForDisappearance(of: alert, "OK should close the alert")

        // Nothing was sent, so nothing may be lost: the reporter is still up with the note.
        XCTAssertTrue(message.exists, "The reporter should stay open after the alert")
        XCTAssertEqual(message.value as? String, note, "The note should still be there to send again")
        XCTAssertFalse(app.overlay("catchdev.reporter.success").exists)
        XCTAssertFalse(app.overlay("catchdev.reporter.queued").exists)
        XCTAssertTrue(app.buttons["catchdev.reporter.send"].isHittable, "Send should be usable again")

        // The app is told why, once, as the docs say.
        app.buttons["catchdev.reporter.cancel"].tap()
        waitForDisappearance(of: message, "Close should dismiss the reporter")
        waitForProbe("lastSent", in: app, toRead: "failure server(status: 401)",
                     "onFeedbackSent should report the rejection")
        XCTAssertEqual(app.probe("sentCount").label, "1", "onFeedbackSent should fire once per report")
    }

    /// The reporter from an app whose whole window is SwiftUI: opened from a SwiftUI button,
    /// presented over a hosting controller. The screen is named by its `navigationTitle`.
    // check: ios <run>-swiftui <sdk version> type=feedback screenName=Nearby attachments=1 kind.screenshot=1 traceId~="^[0-9a-f]{32}$"
    func testSendsAReportFromASwiftUIScreen() throws {
        let run = try run(named: "swiftui")
        let app = try launchApp(run: run, arguments: ["-CatchDevSwiftUIHost"])

        XCTAssertTrue(app.staticTexts["Cafés near you"].waitForExistence(timeout: 60),
                      "The SwiftUI screen should be the app's window")
        let message = openReporter(app, trigger: "example.swiftui.sendFeedback")
        XCTAssertTrue(app.otherElements["catchdev.reporter.attachment.0"].waitForExistence(timeout: 10),
                      "The SwiftUI screen should be captured and attached")
        message.tap()
        message.typeText("SDK e2e \(run): a report from a SwiftUI screen")
        tapSendAboveTheKeyboard(app)
        _ = waitForReportSent(app)

        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done should close the reporter")
        XCTAssertTrue(app.buttons["example.swiftui.sendFeedback"].isHittable,
                      "The SwiftUI screen should be back and usable")
    }

    /// The "Shake to Report" hint, with the config the real backend gives for the app: a new app's
    /// has the hint on. The test then shakes the device, as a person who reads it might, and sends
    /// from the reporter that opens. No hint within a minute means the backend gave no config with
    /// the hint on.
    // check: ios <run>-hint <sdk version> type=feedback screenName=Nearby attachments=1 kind.screenshot=1 severity=- area=- traceId~="^[0-9a-f]{32}$"
    func testTheHintFromARealBackendOpensTheReporter() throws {
        let run = try run(named: "hint")
        let app = try launchApp(run: run)
        XCTAssertTrue(app.buttons["example.sendFeedback"].waitForExistence(timeout: 60), "Example app should launch")

        let hint = app.staticTexts["catchdev.shakeHint"]
        XCTAssertTrue(
            hint.waitForExistence(timeout: 60),
            "The hint should come once the backend has given its config (GET /api/v1/feedback/config), with the hint on"
        )
        XCTAssertEqual(hint.label, "Shake to report")
        shake()

        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), "A shake should open the reporter")
        XCTAssertFalse(hint.exists, "The hint is gone once the reporter is up")
        message.tap()
        message.typeText("SDK e2e \(run): shaken after the Shake to Report hint")
        tapSendAboveTheKeyboard(app)
        let id = waitForReportSent(app)

        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done on the success screen should close the reporter")
        waitForProbe("lastSent", in: app, toRead: "success \(id)", "onFeedbackSent should report success")
        XCTAssertFalse(hint.exists, "The hint doesn't come twice in a launch")
    }
}

/// The offline queue across launches, against a real backend that is down and then back:
/// two tests, run by two xcodebuild calls, in this order.
///
///     scripts/sdk-e2e.sh down <dir>
///     xcodebuild test … -only-testing:CatchDevExampleUITests/RealBackendOfflineQueueUITests/testAReportSentWhileTheBackendIsDownIsSavedForLater
///     scripts/sdk-e2e.sh up <dir>
///     xcodebuild test … -only-testing:CatchDevExampleUITests/RealBackendOfflineQueueUITests/testTheSavedReportIsDeliveredOnTheNextLaunch
///
/// The check above the second test fails on two reports for one run, which is how the job
/// knows the report was delivered once.
final class RealBackendOfflineQueueUITests: RealBackendTestCase {

    func testAReportSentWhileTheBackendIsDownIsSavedForLater() throws {
        let run = try run(named: "offline")
        let app = try launchApp(run: run)

        let message = openReporter(app)
        message.tap()
        message.typeText("SDK e2e \(run): sent while the backend was down")
        tapSendAboveTheKeyboard(app)

        let saved = app.overlay("catchdev.reporter.queued")
        let sent = app.overlay("catchdev.reporter.success")
        wait(timeout: 120) { saved.exists || sent.exists }
        XCTAssertFalse(sent.exists, "The backend took the report: stop it before this test (scripts/sdk-e2e.sh down)")
        XCTAssertTrue(saved.exists, "A report that can't reach the backend should end on the saved-for-later screen")
        XCTAssertTrue(app.staticTexts["Saved for later"].exists)

        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done should close the reporter")
        // Not delivered, so the app has been told nothing yet.
        XCTAssertEqual(app.probe("sentCount").label, "0", "onFeedbackSent should wait for the delivery")
        XCTAssertEqual(app.probe("lastSent").label, "-")

        // The report now exists only in the outbox on disk.
        app.terminate()
    }

    // check: ios <run>-offline <sdk version> type=feedback screenName=Nearby attachments=1 kind.screenshot=1 traceId~="^[0-9a-f]{32}$"
    func testTheSavedReportIsDeliveredOnTheNextLaunch() throws {
        let run = try run(named: "offline")
        // As a relaunch is: the outbox is left as the last launch wrote it.
        let app = try launchApp(run: run, arguments: ["-CatchDevKeepOutbox"])

        // Nobody opens the reporter. Starting the SDK is what sends the saved report.
        XCTAssertTrue(app.buttons["example.sendFeedback"].waitForExistence(timeout: 60), "Example app should launch")
        let outcome = app.probe("lastSent")
        let delivered = wait(timeout: 120) { outcome.exists && outcome.label.hasPrefix("success ") }
        XCTAssertTrue(
            delivered,
            "The report saved by the last launch was not delivered (lastSent reads "
                + "\"\(outcome.exists ? outcome.label : "nothing")\"). Is the backend up, and did the "
                + "saved-for-later test run first?"
        )
        XCTAssertEqual(app.probe("sentCount").label, "1", "onFeedbackSent should fire once for the saved report")
    }
}
