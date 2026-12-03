import SwiftUI
import XCTest
@_spi(CatchDevTesting) import CatchDev

/// What the tests of screen names share: a real screen in the app's key window, and what the SDK
/// then calls it, in a report and in the trail. The tracker is the one the example app started.
class ScreenTestCase: XCTestCase {
    private(set) var window: UIWindow?

    override func setUp() {
        super.setUp()
        // Each step goes on from the one before it.
        continueAfterFailure = false
    }

    override func tearDown() {
        closeWindow()
        CatchDev.isAutomaticBreadcrumbsEnabled = true
        CatchDev.reset()
        super.tearDown()
    }

    /// Screens that stayed would still follow their model, and be in the trail.
    private func closeWindow() {
        if let root = window?.rootViewController, root.presentedViewController != nil {
            root.dismiss(animated: false)
            spin(until: { root.presentedViewController == nil })
        }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }

    /// Make `root` the app's whole window, with an empty trail.
    func show(_ root: UIViewController) {
        closeWindow()
        spin(until: { false }, timeout: 0.05) // what an earlier step or test still had to record
        CatchDev.reset()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
    }

    /// Make `view` the app's whole window, in a hosting controller, as a SwiftUI app has it.
    @discardableResult
    func show<Content: View>(_ view: Content) -> UIHostingController<Content> {
        let root = UIHostingController(rootView: view)
        show(root)
        return root
    }

    /// The screen a report opened now would name.
    var screenOfAReport: String? {
        UIApplication.cdv_topViewController().map { ScreenName.forReport(over: $0) }
    }

    /// Wait until a report would name `screen` and the trail is `trail`, and see that both stay so.
    func assertScreen(
        _ screen: String, trail: [String], file: StaticString = #filePath, line: UInt = #line
    ) {
        let isSo = { self.screenOfAReport == screen && CatchDevReporterTesting.breadcrumbs == trail }
        spin(until: isSo)
        spin(until: { !isSo() }, timeout: 0.4)
        XCTAssertEqual(screenOfAReport, screen, "the report's own screen", file: file, line: line)
        XCTAssertEqual(CatchDevReporterTesting.breadcrumbs, trail, "the trail", file: file, line: line)
    }

    /// (A sheet can take more than 5 seconds to appear in CI's simulators.)
    func spin(until condition: () -> Bool, timeout: TimeInterval = 20) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }
}
