import XCTest

/// Sends one report through the real reporter to a real Catch backend, the way a person
/// would: type a note, then tap Send with the keyboard still up.
///
/// Skipped unless the test runner is given a backend. xcodebuild passes any
/// `TEST_RUNNER_<NAME>` variable to the runner as `<NAME>`, so run it with
/// `TEST_RUNNER_CATCH_E2E_ENDPOINT`, `TEST_RUNNER_CATCH_E2E_KEY` and optionally
/// `TEST_RUNNER_CATCH_E2E_RUN` set. The monorepo's SDK e2e job does that against a local
/// backend, then checks what the backend stored for that run.
final class RealBackendUITests: XCTestCase {

    func testSendsAReportToARealBackend() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["CATCH_E2E_ENDPOINT"], !endpoint.isEmpty,
              let key = environment["CATCH_E2E_KEY"], !key.isEmpty else {
            throw XCTSkip("No backend given: set TEST_RUNNER_CATCH_E2E_ENDPOINT and TEST_RUNNER_CATCH_E2E_KEY")
        }
        let run = environment["CATCH_E2E_RUN"].flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        continueAfterFailure = false

        let app = XCUIApplication()
        // Keeps the sending spinner still (an endless animation stalls XCUITest snapshots);
        // the backend in the environment replaces the mock server.
        app.launchArguments += ["-CatchDevUITest"]
        app.launchEnvironment["CATCH_E2E_ENDPOINT"] = endpoint
        app.launchEnvironment["CATCH_E2E_KEY"] = key
        app.launchEnvironment["CATCH_E2E_RUN"] = run
        app.launch()

        let trigger = app.buttons["example.sendFeedback"]
        XCTAssertTrue(trigger.waitForExistence(timeout: 20), "Example app should launch")
        trigger.tap()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10), "Reporter should appear")
        message.tap()
        message.typeText("SDK e2e \(run): a report from the iOS example app")

        let send = app.buttons["catchdev.reporter.send"]
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1,
                                     "Send is under the keyboard: \(send.frame) vs \(keyboard.frame)")
        }
        send.tap()

        XCTAssertTrue(app.descendants(matching: .any)["catchdev.reporter.success"].waitForExistence(timeout: 90),
                      "No success screen after Send")
        XCTAssertTrue(app.staticTexts["Report sent"].waitForExistence(timeout: 5),
                      "Expected \"Report sent\", not \"Saved for later\" (the backend didn't take it)")
    }
}
