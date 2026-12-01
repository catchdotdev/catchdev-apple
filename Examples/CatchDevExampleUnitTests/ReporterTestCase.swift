import XCTest
@_spi(CatchDevTesting) import CatchDev

/// What the app-hosted tests of the reporter and its Record flow share: a screen of the app to
/// open the reporter over, and a way to start a recording from it and to find its Stop control.
///
/// The simulator has no ReplayKit, so the recorder is the stand-in the UI tests use too: it
/// starts at once and stops with a small file. Record is off unless an app turns it on
/// (`CatchDev.isScreenRecordingEnabled`), so these tests turn it on, and back off after.
class ReporterTestCase: XCTestCase {
    var window: UIWindow?

    override func setUp() {
        super.setUp()
        CatchDev.isScreenRecordingEnabled = true
        CatchDevReporterTesting.stubsScreenRecording = true
        recordingFiles().forEach { try? FileManager.default.removeItem(at: $0) }
    }

    override func tearDown() {
        // Close a reporter the test left up, and let it finish closing: the SDK opens the next
        // one only once this one has told it that it is gone.
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        CatchDev.reset() // ends a Record flow a failed test left running
        CatchDev.isScreenRecordingEnabled = false
        CatchDevReporterTesting.stubsScreenRecording = false
        CatchDevReporterTesting.stubRecordingCannotBeRead = false
        CatchDevReporterTesting.screenshotsFail = false
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// A screen of the app, in the key window, for the reporter to open over.
    func showHostScreen() -> UIViewController {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let host = UIViewController()
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)
        return host
    }

    func spin(until condition: () -> Bool, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let hit = find(id, in: subview) { return hit }
        }
        return nil
    }

    /// `CatchDev.presentReporter()` over `host`, once its form is on screen and it has finished
    /// sliding in.
    func openReporter(over host: UIViewController) throws -> UIViewController {
        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        spin(until: { host.presentedViewController?.isBeingPresented == false })
        return try XCTUnwrap(host.presentedViewController, "the reporter did not open")
    }

    func message(in reporter: UIViewController) throws -> UITextView {
        try XCTUnwrap(find(CatchDevReporterAccessibility.message, in: reporter.view) as? UITextView)
    }

    /// The app's sign-in, shown the way an app shows one: on its top view controller, which is
    /// the reporter or one of the reporter's own screens. Returns once it is on screen.
    func showTheAppsSignIn(file: StaticString = #filePath, line: UInt = #line) throws -> UIViewController {
        let signIn = UIViewController()
        try XCTUnwrap(UIApplication.cdv_topViewController(), file: file, line: line).present(signIn, animated: false)
        spin(until: { signIn.view.window != nil })
        XCTAssertNotNil(signIn.view.window, "precondition: the app's sign-in is up", file: file, line: line)
        return signIn
    }

    /// Type `note` into a reporter over `host` and tap Record. Returns once the reporter has
    /// gone and the screen is being recorded.
    func startRecording(from host: UIViewController, note: String) throws {
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = note
        let record = try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)
        record.sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController == nil && CatchDevReporterTesting.isRecordingScreen })
        XCTAssertTrue(CatchDevReporterTesting.isRecordingScreen, "precondition: the screen is being recorded")
        XCTAssertNil(host.presentedViewController, "precondition: the reporter has gone for the recording")
        XCTAssertEqual(CatchDevReporterTesting.heldDraftNote, note, "precondition: its draft is held")
    }

    /// The floating Stop control, in whichever window of the app it is.
    func stopControl() -> UIButton? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows where !window.isHidden {
            if let stop = find(CatchDevReporterAccessibility.recordStop, in: window) as? UIButton { return stop }
        }
        return nil
    }

    /// The recordings the recorder has written and nobody has deleted yet.
    func recordingFiles() -> [URL] {
        let directory = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("catchdev-recording-") }.map { directory.appendingPathComponent($0) }
    }
}

extension XCTestCase {
    /// Wait until `window` has been drawn once. Until then a snapshot of it is incomplete
    /// (`drawHierarchy` says so), and the SDK attaches no screenshot. A person never opens the
    /// reporter on a window that new; a test that opens one at once does.
    func waitUntilDrawn(_ window: UIWindow, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        func drawn() -> Bool {
            var complete = false
            _ = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                complete = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            return complete
        }
        while !drawn(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }
}
