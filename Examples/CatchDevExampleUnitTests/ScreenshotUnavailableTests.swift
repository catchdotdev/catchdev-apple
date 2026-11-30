import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The reporter attaches a screenshot of the screen it opened on. When that capture fails (no
/// window to draw, or an image that can't be encoded) the report goes without one, and the
/// reporter says so instead of leaving the user to think the screen went along.
final class ScreenshotUnavailableTests: XCTestCase {
    private var window: UIWindow?
    private var savedScreenshotSetting = true

    override func setUp() {
        super.setUp()
        savedScreenshotSetting = CatchDev.isScreenshotAttachmentEnabled
    }

    override func tearDown() {
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        CatchDevReporterTesting.screenshotsFail = false
        CatchDev.isScreenshotAttachmentEnabled = savedScreenshotSetting
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let hit = find(id, in: subview) { return hit }
        }
        return nil
    }

    /// `CatchDev.presentReporter()` over a screen of the app, once the reporter's form is up.
    private func openReporter() throws -> UIViewController {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)

        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        return try XCTUnwrap(host.presentedViewController, "the reporter did not open")
    }

    private func note(in reporter: UIViewController) throws -> UILabel {
        try XCTUnwrap(find(CatchDevReporterAccessibility.screenshotUnavailable, in: reporter.view) as? UILabel)
    }

    /// `drawHierarchy` answers false when part of the screen couldn't be drawn, and the image
    /// is then blank, or worse. That is no screenshot. It used to be attached all the same.
    func testASnapshotThatCouldNotBeDrawnIsNoScreenshot() throws {
        _ = try openReporter() // the app's screen and the reporter over it, both drawn
        XCTAssertNotNil(CatchDevReporterTesting.captureScreen(), "precondition: a screen that draws gives a screenshot")

        CatchDevReporterTesting.screenshotsFail = true // drawHierarchy now answers false

        XCTAssertNil(CatchDevReporterTesting.captureScreen())
    }

    /// The capture fails as above (the snapshot is incomplete), and the reporter opens without
    /// a screenshot, saying so.
    func testWhenTheScreenCannotBeCapturedTheReporterSaysSo() throws {
        CatchDevReporterTesting.screenshotsFail = true

        let reporter = try openReporter()

        XCTAssertFalse(try note(in: reporter).isHidden, "the reporter should say there is no screenshot")
        XCTAssertEqual(try note(in: reporter).text, "The screen couldn’t be captured, so no screenshot is attached.")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "and nothing is attached")
    }

    func testWithAScreenshotThereIsNoNote() throws {
        let reporter = try openReporter()

        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "precondition: a screenshot")
        XCTAssertTrue(try note(in: reporter).isHidden)
    }

    /// Nothing failed: the app turned screenshots off, and the reporter has nothing to explain.
    func testWithScreenshotsTurnedOffThereIsNoNote() throws {
        CatchDev.isScreenshotAttachmentEnabled = false
        CatchDevReporterTesting.screenshotsFail = true

        let reporter = try openReporter()

        XCTAssertTrue(try note(in: reporter).isHidden)
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view))
    }
}
