import XCTest

/// What a report from a SwiftUI app says about its screens: the one it was sent from, and the
/// ones before it. Each test goes to a screen as a person does, shakes, and sends the report to
/// the example app's mock server.
final class SwiftUIScreenUITests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest", "-CatchDevSwiftUIHost"]
        app.launch()
        XCTAssertTrue(app.staticTexts["A SwiftUI screen"].waitForExistence(timeout: 60), "Example app should launch")
        return app
    }

    /// Shake on the screen that is showing, send a report, and check what it says.
    private func assertReport(
        from app: XCUIApplication, namesScreen screen: String, trail: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        shake()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), "Reporter should appear", file: file, line: line)
        message.tap()
        message.typeText("From \(screen)")
        app.buttons["catchdev.reporter.send"].tap()
        XCTAssertTrue(app.overlay("catchdev.reporter.success").waitForExistence(timeout: 90),
                      "No success screen after Send", file: file, line: line)
        waitForProbe("lastMessage", in: app, toRead: "From \(screen)", "The report should arrive", file: file, line: line)
        XCTAssertEqual(app.probe("lastScreenName").label, screen, "the report's own screen", file: file, line: line)
        XCTAssertEqual(app.probe("lastBreadcrumbs").label, trail, "the trail", file: file, line: line)
        app.buttons["catchdev.reporter.success.done"].tap()
        waitForDisappearance(of: message, "Done should close the reporter", file: file, line: line)
    }

    private func goTo(_ button: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons[button].tap()
        XCTAssertTrue(app.staticTexts["The main event"].waitForExistence(timeout: 10),
                      "\(button) should open its screen", file: file, line: line)
    }

    /// Tap Back where it is, rather than the element: the labels of the debug probe lie over it.
    /// They let a touch through, but XCUITest takes them for something in its way.
    private func goBack(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.navigationBars.buttons.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["A SwiftUI screen"].waitForExistence(timeout: 10), "Back should go back", file: file, line: line)
    }

    // MARK: - With nothing for the app to do

    /// The app also calls `setScreen` before `start`, when there is no window yet
    /// (`AppDelegate`). It must do nothing, and the trail must not have it.
    func testAScreenPushedWithATitleIsSentUnderItAndTheWayBackIsInTheTrail() {
        let app = launchApp()
        goTo("With a title", in: app)
        assertReport(from: app, namesScreen: "Fight card", trail: "SwiftUI Home > Fight card")

        goBack(in: app)
        assertReport(from: app, namesScreen: "SwiftUI Home", trail: "SwiftUI Home > Fight card > SwiftUI Home")
    }

    func testAScreenPushedWithoutATitleIsSentUnderTheNameOfItsView() {
        let app = launchApp()
        goTo("Without a title", in: app)
        assertReport(from: app, namesScreen: "SwiftUIDetailView", trail: "SwiftUI Home > SwiftUIDetailView")
    }

    func testATabWithoutATitleIsSentUnderItsLabel() {
        let app = launchApp()
        app.tabBars.buttons["Profile"].tap()
        XCTAssertTrue(app.staticTexts["The main event"].waitForExistence(timeout: 10), "The tab should show")
        assertReport(from: app, namesScreen: "Profile", trail: "SwiftUI Home > Profile")
    }

    func testASheetIsSentUnderItsOwnTitle() {
        let app = launchApp()
        goTo("A sheet", in: app)
        assertReport(from: app, namesScreen: "Edit profile", trail: "SwiftUI Home > Edit profile")
    }

    // MARK: - With `catchdevScreen`

    func testAScreenNamedWithTheModifierIsSentUnderThatName() {
        let app = launchApp()
        goTo("With a name", in: app)
        assertReport(from: app, namesScreen: "Order", trail: "SwiftUI Home > Order")
    }

    func testEachScreenOfACustomSwitcherIsSentUnderItsName() {
        let app = launchApp()
        app.tabBars.buttons["Rounds"].tap()
        XCTAssertTrue(app.staticTexts["The first round"].waitForExistence(timeout: 10), "The tab should show")
        app.buttons["Round 2"].tap()
        XCTAssertTrue(app.staticTexts["The second round"].waitForExistence(timeout: 10), "The switcher should switch")
        waitForDisappearance(of: app.staticTexts["The first round"], "The first screen should go")
        assertReport(from: app, namesScreen: "Round 2", trail: "SwiftUI Home > Round 1 > Round 2")
    }

    /// A finger can pull in the next page and let it go again. UIKit then keeps that page ready, and
    /// the report is still from the one that the user stayed on.
    func testACarouselIsSentUnderTheNameOfThePageThatTheUserIsOn() {
        let app = launchApp()
        app.tabBars.buttons["Steps"].tap()
        XCTAssertTrue(app.staticTexts["Step 1 of 3"].waitForExistence(timeout: 10), "The tab should show")
        pull(from: 0.8, to: 0.6, in: app)
        assertReport(from: app, namesScreen: "Step 1", trail: "SwiftUI Home > Step 1")

        app.swipeLeft()
        XCTAssertTrue(wait(timeout: 10) { app.staticTexts["Step 2 of 3"].isHittable }, "The swipe should turn the page")
        pull(from: 0.8, to: 0.6, in: app)
        pull(from: 0.2, to: 0.4, in: app)
        assertReport(from: app, namesScreen: "Step 2", trail: "SwiftUI Home > Step 1 > Step 2")
    }

    /// Drag slowly, by a part of the app's width, and hold still before letting go: the page goes back.
    private func pull(from start: Double, to end: Double, in app: XCUIApplication) {
        let finger = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.4))
        finger.press(
            forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.4)),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
    }

    /// Two screens with the same content, one of them named: for VoiceOver, and for a finger, they
    /// are the same screen.
    func testTheModifierChangesNothingThatCanBeSeenReadOrTapped() throws {
        let app = launchApp()
        var screens: [[String]] = []
        for screen in ["Without a title", "With a name"] {
            goTo(screen, in: app)
            app.buttons["example.swiftui.detail.tap"].tap()
            XCTAssertTrue(app.buttons["Tapped 1 times"].waitForExistence(timeout: 10), "The button should take the tap")
            waitForDisappearance(of: app.buttons["With a name"], "The push should be over")
            screens.append(try elements(of: app.snapshot()))
            goBack(in: app)
        }
        XCTAssertTrue(screens[0].contains { $0.contains("The main event") }, "\(screens[0])")
        XCTAssertEqual(screens[0], screens[1])
    }

    /// Every element there is, with its kind, its label and its place on the screen.
    private func elements(of snapshot: XCUIElementSnapshot, depth: Int = 0) -> [String] {
        ["\(depth) \(snapshot.elementType.rawValue) \(snapshot.identifier) \(snapshot.label) \(snapshot.frame)"]
            + snapshot.children.flatMap { elements(of: $0, depth: depth + 1) }
    }
}
