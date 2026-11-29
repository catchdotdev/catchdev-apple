import XCTest
@_spi(CatchDevTesting) import CatchDev

/// What opens the reporter over an app's screen, in the app as shipped: a shake, unless the
/// app turned shake-to-report off, and `CatchDev.presentReporter()`.
///
/// `presentReporter()` can be called again before the first reporter is on screen (two
/// shakes in a row) or while it is up (a shake over the reporter). Neither may stack a second
/// reporter on the first, and once the reporter is closed the next call must open one again.
final class ReporterPresentationTests: XCTestCase {
    private var window: UIWindow?
    private var savedShakeToReport = true

    override func setUp() {
        super.setUp()
        savedShakeToReport = CatchDev.isShakeToReportEnabled
    }

    override func tearDown() {
        CatchDev.isShakeToReportEnabled = savedShakeToReport
        // Close a reporter the test left up, and let it finish closing: the SDK opens the
        // next one only once this one has told it that it is gone.
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// A screen of the app, in the key window, for the reporter to open over.
    private func showHostScreen() -> UIViewController {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        return host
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

    /// UIKit tells an app about a shake by calling `motionEnded` on its window, which is where
    /// the SDK listens. This is that call, made directly; `ShakeUITests` shakes the simulator
    /// itself. Until Nov 2026 the call threw ("unrecognized selector"), shake-to-report on or
    /// off: the SDK's hook reached UIKit's own method under the hook's name, and UIKit passed
    /// that name on to the next responder.
    func testAShakeOpensTheReporter() throws {
        let host = showHostScreen()
        XCTAssertTrue(CatchDev.isShakeToReportEnabled, "shake-to-report is on unless the app turns it off")

        window?.motionEnded(.motionShake, with: nil)

        // Presented, and far enough along that its form is there: it is the reporter.
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController, "the shake did not open the reporter")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.message, in: reporter.view), "it is the reporter")
    }

    func testAShakeOpensNothingOnceTheAppTurnsShakeToReportOff() throws {
        let host = showHostScreen()
        CatchDev.isShakeToReportEnabled = false

        window?.motionEnded(.motionShake, with: nil)

        // Long enough for the reporter, had the shake been taken, to be presented.
        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "the shake must be ignored")
    }

    func testCallsWhileTheReporterIsOpeningOrUpOpenNoSecondOneAndClosingItAllowsTheNext() throws {
        let host = showHostScreen()

        CatchDev.presentReporter()
        CatchDev.presentReporter() // before the first is on screen
        spin(until: { host.presentedViewController?.isBeingPresented == false })
        let reporter = try XCTUnwrap(host.presentedViewController, "the reporter did not open")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.message, in: reporter.view), "it is the reporter")

        CatchDev.presentReporter() // while it is up
        // Long enough for another reporter, had one been started, to be presented.
        spin(until: { reporter.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(reporter.presentedViewController, "no call may open a reporter on top of the reporter")

        reporter.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })
        XCTAssertNil(host.presentedViewController, "precondition: the reporter is closed")

        CatchDev.presentReporter()
        spin(until: { host.presentedViewController != nil })
        XCTAssertNotNil(host.presentedViewController, "closing the reporter should let the next call open it")
    }
}
