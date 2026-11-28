import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The "Sending report…" overlay covers the whole reporter, its Close button included, for as
/// long as the uploads take — which is minutes for a recording on a slow connection. There used
/// to be no way out of it. Now, from the moment the report is safely in the outbox (which
/// delivers it with or without the reporter), the overlay offers "Send in background", and
/// tapping it closes the reporter.
///
/// Before that moment there is deliberately no way out: closing the reporter then would lose
/// the report.
final class SendingOverlayTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// A reporter presented over a host screen, the way `CatchDev.presentReporter()` shows it.
    private func presentReporter() throws -> (host: UIViewController, reporter: UIViewController) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window

        let reporter = CatchDevReporterTesting.makeReporter(attachments: 1, screenshot: true)
        reporter.modalPresentationStyle = .fullScreen
        host.present(reporter, animated: false)
        spin(until: { host.presentedViewController === reporter && reporter.view.window != nil })
        XCTAssertTrue(host.presentedViewController === reporter, "precondition: the reporter is up")
        return (host, reporter)
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 5) {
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

    private func sendInBackgroundButton(in reporter: UIViewController) throws -> UIButton {
        try XCTUnwrap(
            find(CatchDevReporterAccessibility.sendInBackground, in: reporter.view) as? UIButton,
            "the sending overlay has no \"Send in background\" button"
        )
    }

    func testThereIsNoWayOutBeforeTheReportIsSaved() throws {
        let (_, reporter) = try presentReporter()

        CatchDevReporterTesting.showSending(in: reporter, persisted: false)

        XCTAssertNotNil(find(CatchDevReporterAccessibility.sending, in: reporter.view), "the overlay is up")
        XCTAssertTrue(try sendInBackgroundButton(in: reporter).isHidden, "nothing is on disk yet: leaving would lose the report")
    }

    func testOnceTheReportIsSavedTheUserCanLeaveAndTheReporterCloses() throws {
        let (host, reporter) = try presentReporter()

        CatchDevReporterTesting.showSending(in: reporter, persisted: true)

        let button = try sendInBackgroundButton(in: reporter)
        XCTAssertFalse(button.isHidden)
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.configuration?.title, "Send in background")
        reporter.view.layoutIfNeeded()
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: reporter.view)
        XCTAssertTrue(reporter.view.bounds.contains(center), "the button is on screen")
        XCTAssertTrue(
            reporter.view.hitTest(center, with: nil) === button,
            "and a tap there reaches it: nothing covers it"
        )

        button.sendActions(for: .touchUpInside)

        spin(until: { host.presentedViewController == nil })
        XCTAssertNil(host.presentedViewController, "tapping it closes the reporter")
    }
}
