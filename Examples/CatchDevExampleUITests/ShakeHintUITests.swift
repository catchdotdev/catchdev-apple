import XCTest

/// The "Shake to Report" hint in CafeFinder, from launch: it shows once the server has given its
/// config, where the app's team and the app itself have it on, once per interval, and a tap on it
/// opens the reporter, whose screenshot is without it.
///
/// The example app's mock server answers the config as the launch says (`-CatchDevMockHint`), and
/// with a 404 in every other test, so that no hint slides into those.
final class ShakeHintUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest"] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["example.sendFeedback"].waitForExistence(timeout: 60), "Example app should launch")
        return app
    }

    private func hint(in app: XCUIApplication) -> XCUIElement {
        app.buttons["catchdev.shakeHint"]
    }

    /// The hint comes about a second after its config; this is long enough for it to have come.
    private func assertNoHintComes(
        in app: XCUIApplication, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(hint(in: app).waitForExistence(timeout: 6), message, file: file, line: line)
        XCTAssertEqual(app.state, .runningForeground, "the app is still running", file: file, line: line)
    }

    /// Wait until the mock server has been asked for the config.
    private func waitForTheConfigRequest(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        waitForProbe("hintConfigCount", in: app, toRead: "1", "The SDK should ask for the hint's config, once", file: file, line: line)
    }

    func testTheHintComesOnceItsConfigIsDownloadedAndLeavesByItself() {
        let app = launchApp(["-CatchDevMockHint", "enabled"])
        let hint = hint(in: app)

        XCTAssertTrue(hint.waitForExistence(timeout: 20), "The hint should come once its config is there")
        XCTAssertEqual(hint.label, "Shake to Report")
        // In the bottom trailing corner, over none of the app's own buttons.
        let frame = hint.frame, tabBar = app.tabBars.firstMatch.frame
        XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX - 15, "inside the trailing edge: \(frame)")
        XCTAssertGreaterThan(frame.minX, app.frame.midX - 40, "at the trailing side: \(frame)")
        XCTAssertLessThanOrEqual(frame.maxY, tabBar.minY, "above the app's tab bar: \(frame) vs \(tabBar)")
        XCTAssertGreaterThan(frame.minY, app.frame.midY, "at the bottom: \(frame)")

        waitForDisappearance(of: hint, "The hint should leave by itself")
        XCTAssertTrue(app.buttons["example.sendFeedback"].isHittable, "The app is as it was")
        XCTAssertEqual(app.probe("hintConfigCount").label, "1", "the config was asked for once")
        XCTAssertEqual(app.probe("sentCount").label, "0", "and nothing was sent")
    }

    /// The app's team turned the hint off in the dashboard.
    func testNoHintComesWhenTheDashboardHasItOff() {
        let app = launchApp(["-CatchDevMockHint", "disabled"])
        waitForTheConfigRequest(in: app)
        assertNoHintComes(in: app, "The dashboard has the hint off")
    }

    /// The hint shows only with a config that was downloaded: not when the server fails, and not
    /// with a server that has no such route.
    func testNoHintComesWhenItsConfigCannotBeDownloaded() {
        var app = launchApp(["-CatchDevMockHint", "fail"])
        waitForTheConfigRequest(in: app)
        assertNoHintComes(in: app, "The server failed: there is no config")
        app.terminate()

        app = launchApp([])
        waitForTheConfigRequest(in: app)
        assertNoHintComes(in: app, "The server knows no config: 404")
    }

    /// `isShakeHintEnabled = false`: no hint, and the server isn't asked for its config either.
    /// The same with shake-to-report off: there is nothing to hint at.
    func testNoHintComesAndNothingIsAskedWhenTheAppHasItOff() {
        for off in ["-CatchDevNoShakeHint", "-CatchDevNoShake"] {
            let app = launchApp(["-CatchDevMockHint", "enabled", off])
            assertNoHintComes(in: app, "\(off): the app has it off")
            XCTAssertEqual(app.probe("hintConfigCount").label, "0", "\(off): nothing is asked of the server")
            app.terminate()
        }
    }

    /// Shown once, the hint stays away for its interval, over launches. With an interval of 0 it
    /// comes in every launch, and not again when the app comes back to the foreground.
    func testTheHintComesOncePerIntervalAndWithZeroOncePerLaunch() {
        var app = launchApp(["-CatchDevMockHint", "enabled"])
        XCTAssertTrue(hint(in: app).waitForExistence(timeout: 20), "The first launch shows the hint")
        app.terminate()

        // As a relaunch is: what the last launch wrote is kept.
        app = launchApp(["-CatchDevMockHint", "enabled", "-CatchDevKeepOutbox"])
        waitForTheConfigRequest(in: app)
        assertNoHintComes(in: app, "Shown a moment ago, and the interval is 7 days")
        app.terminate()

        app = launchApp(["-CatchDevMockHint", "enabled", "-CatchDevKeepOutbox", "-CatchDevShakeHintInterval", "0"])
        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "With an interval of 0 every launch shows the hint")
        waitForDisappearance(of: hint, "The hint should leave by itself")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 20), "precondition: the app is in the background")
        app.activate()
        XCTAssertTrue(app.buttons["example.sendFeedback"].waitForExistence(timeout: 20), "The app should come back")
        assertNoHintComes(in: app, "Back in the foreground, in the same launch: not again")
    }

    /// A tap on the hint is a shake: the reporter opens, and the screenshot it sends shows the
    /// screen without the hint.
    func testATapOnTheHintOpensTheReporterAndItsScreenshotIsWithoutTheHint() throws {
        // Magenta under green words: colours nothing else in CafeFinder has.
        let app = launchApp(["-CatchDevMockHint", "styled"])
        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "The hint should come")
        let hintFrame = hint.frame

        hint.tap()

        try sendAndAssertTheScreenshotHasNoHint(app, whereTheHintWas: hintFrame, "A tap on the hint should open the reporter")
    }

    /// A shake while the hint is up: the hint goes, and the screenshot of that moment is without it.
    func testAShakeWhileTheHintIsUpSendsAScreenshotWithoutIt() throws {
        let app = launchApp(["-CatchDevMockHint", "styled"])
        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "The hint should come")
        let hintFrame = hint.frame

        shake()

        try sendAndAssertTheScreenshotHasNoHint(app, whereTheHintWas: hintFrame, "A shake should open the reporter")
    }

    /// The reporter is up: send its report, and read the screenshot the mock server got.
    private func sendAndAssertTheScreenshotHasNoHint(
        _ app: XCUIApplication, whereTheHintWas hintFrame: CGRect, _ opened: String
    ) throws {
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), opened)
        XCTAssertFalse(hint(in: app).exists, "The hint is gone")
        XCTAssertTrue(
            app.descendants(matching: .any)["catchdev.reporter.attachment.0"].waitForExistence(timeout: 5),
            "with a screenshot of the screen the hint was on"
        )
        message.tap()
        message.typeText("From the hint")
        app.buttons["catchdev.reporter.send"].tap()
        XCTAssertTrue(app.overlay("catchdev.reporter.success").waitForExistence(timeout: 90), "No success screen after Send")
        waitForProbe("lastMessage", in: app, toRead: "From the hint", "The report should arrive")
        waitForProbe("lastScreenName", in: app, toRead: "Nearby", "from the screen the hint was on")

        let screenshot = try latestUpload(from: app)
        let scale = CGFloat(screenshot.width) / app.frame.width
        // Magenta: the styled hint's background, which nothing else in CafeFinder has.
        let isTheHint: ((r: Int, g: Int, b: Int)) -> Bool = { $0.r > 200 && $0.g < 60 && $0.b > 200 }
        let inPlace = try share(of: screenshot, in: hintFrame, scale: scale, matches: isTheHint)
        XCTAssertEqual(inPlace, 0, "where the hint was, in the screenshot")
        let whole = try share(of: screenshot, in: app.frame, scale: scale, matches: isTheHint)
        XCTAssertEqual(whole, 0, "and anywhere else in it")
    }

    // MARK: - In an app that does things of its own

    /// "Tap anywhere to close the keyboard": the app has a tap recognizer on its window, which
    /// sees every touch. A tap on the hint is still the hint's, and not also the app's.
    func testATapOnTheHintOpensTheReporterInAnAppWithATapRecognizerOnItsWindow() {
        let app = launchApp(["-CatchDevMockHint", "styled", "-CatchDevWindowTap"])
        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "The hint should come")

        hint.tap()

        XCTAssertTrue(
            app.textViews["catchdev.reporter.message"].waitForExistence(timeout: 10),
            "A tap on the hint should open the reporter, whatever recognizers the app has on its window"
        )
        XCTAssertEqual(app.staticTexts["example.windowTaps"].label, "0", "and the app's own recognizer did not fire for it")
    }

    /// With the keyboard up the hint would be under it, seen by nobody, and counted as shown.
    /// It waits, and comes when the keyboard is gone.
    func testNoHintComesUnderAKeyboardAndItComesWhenTheKeyboardIsGone() throws {
        let app = launchApp(["-CatchDevMockHint", "styled", "-CatchDevKeyboardUp", "-CatchDevWindowTap"])
        let keyboard = app.keyboards.firstMatch
        try XCTSkipUnless(keyboard.waitForExistence(timeout: 10), "this simulator shows no keyboard on screen")
        waitForTheConfigRequest(in: app)
        assertNoHintComes(in: app, "The keyboard is up: no hint under it")
        XCTAssertTrue(keyboard.exists, "precondition: the keyboard was up all that time")

        // The app closes its keyboard at a tap anywhere.
        let taps = app.staticTexts["example.windowTaps"]
        app.staticTexts["Cafés near you"].tap()
        XCTAssertTrue(wait(timeout: 5) { taps.label == "1" }, "precondition: the app's recognizer fired, and has \(taps.label)")
        waitForDisappearance(of: keyboard, "The tap should close the keyboard")

        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 10), "The hint was not counted as shown: it comes now")
        XCTAssertTrue(hint.isHittable, "where it can be seen")
    }

    /// The device turns while the hint is up: it stays inside the window and above the tab bar.
    func testTheHintKeepsClearOfTheTabBarWhenTheDeviceTurns() throws {
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(["-CatchDevMockHint", "styled"])
        let hint = hint(in: app)
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "The hint should come")

        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        XCTAssertTrue(wait(timeout: 5) { window.frame.width > window.frame.height }, "precondition: the app turned")
        usleep(600_000) // the turn's own animation
        // A hint whose four seconds ended during the turn is on its way out, and has no place to check.
        try XCTSkipUnless(hint.exists && hint.isHittable, "the hint's four seconds were over before the device had turned")

        let frame = hint.frame, tabBar = app.tabBars.firstMatch.frame
        XCTAssertLessThanOrEqual(frame.maxX, window.frame.maxX, "inside the window: \(frame) in \(window.frame)")
        XCTAssertLessThanOrEqual(frame.maxY, window.frame.maxY, "inside the window: \(frame) in \(window.frame)")
        if tabBar.minY > window.frame.midY {
            XCTAssertLessThanOrEqual(frame.maxY, tabBar.minY, "above the tab bar as it is now: \(frame) vs \(tabBar)")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The app is left during the second before the hint: its time comes in the background. It
    /// is shown at the return.
    func testAHintWhoseTimeCameWhileTheAppWasAwayComesAtTheReturn() {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest", "-CatchDevMockHint", "styled"]
        app.launch()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 20))
        sleep(3)

        app.activate()

        XCTAssertTrue(hint(in: app).waitForExistence(timeout: 10), "The hint should come at the return")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
