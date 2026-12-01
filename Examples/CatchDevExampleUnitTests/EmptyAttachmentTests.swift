import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The server refuses to take an empty upload, so an empty attachment would wait in the outbox,
/// retried for a week, and never arrive. The reporter refuses one where it is attached and says
/// why: an empty file picked with Attach, and a recording that came out empty.
final class EmptyAttachmentTests: XCTestCase {
    private var window: UIWindow?
    private var files: [URL] = []

    override func tearDown() {
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        CatchDev.reset() // ends a Record flow a failed test left running
        CatchDev.isScreenRecordingEnabled = false
        CatchDevReporterTesting.stubsScreenRecording = false
        CatchDevReporterTesting.stubRecordsNothing = false
        window?.isHidden = true
        window = nil
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        files = []
        super.tearDown()
    }

    private func show(_ root: UIViewController) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.view.layoutIfNeeded()
        self.window = window
        waitUntilDrawn(window)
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

    private func file(_ bytes: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("catchdev-\(UUID().uuidString).txt")
        try bytes.write(to: url)
        files.append(url)
        return url
    }

    func testAnEmptyFileIsRefusedAndTheUserIsTold() throws {
        let reporter = CatchDevReporterTesting.makeReporter(attachments: 1, screenshot: true)
        show(reporter)

        CatchDevReporterTesting.pick(try file(Data()), in: reporter)

        spin(until: { reporter.presentedViewController is UIAlertController })
        let alert = try XCTUnwrap(reporter.presentedViewController as? UIAlertController, "the user should be told")
        XCTAssertEqual(alert.title, "Couldn’t attach")
        XCTAssertEqual(alert.message, "That file is empty. Try a different one.")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(1), in: reporter.view), "the empty file is not attached")
    }

    func testAFileWithSomethingInItIsAttached() throws {
        let reporter = CatchDevReporterTesting.makeReporter(attachments: 1, screenshot: true)
        show(reporter)

        CatchDevReporterTesting.pick(try file(Data("x".utf8)), in: reporter)

        spin(until: { self.find(CatchDevReporterAccessibility.attachment(1), in: reporter.view) != nil })
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(1), in: reporter.view), "a one-byte file is attached")
        XCTAssertNil(reporter.presentedViewController, "with nothing to say about it")
    }

    /// The reporter comes back from the recording with the note, without the clip, and says why.
    func testARecordingThatCameOutEmptyIsRefusedAndTheUserIsTold() throws {
        CatchDev.isScreenRecordingEnabled = true // Record is offered only when the app turns it on
        CatchDevReporterTesting.stubsScreenRecording = true // the simulator has no ReplayKit
        CatchDevReporterTesting.stubRecordsNothing = true
        let host = UIViewController()
        show(host)
        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController, "the reporter did not open")
        try XCTUnwrap(find(CatchDevReporterAccessibility.message, in: reporter.view) as? UITextView).text = "The list jumps"
        try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)
            .sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController == nil && CatchDevReporterTesting.isRecordingScreen })
        XCTAssertTrue(CatchDevReporterTesting.isRecordingScreen, "precondition: the screen is being recorded")

        let stop = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap { self.find(CatchDevReporterAccessibility.recordStop, in: $0) as? UIButton }
            .first
        try XCTUnwrap(stop, "no Stop control").sendActions(for: .touchUpInside)

        spin(until: { host.presentedViewController?.presentedViewController is UIAlertController })
        let back = try XCTUnwrap(host.presentedViewController, "the reporter should come back")
        let alert = try XCTUnwrap(back.presentedViewController as? UIAlertController, "the user should be told")
        XCTAssertEqual(alert.title, "Couldn’t attach")
        XCTAssertEqual(alert.message, "That recording is empty. Try recording again.")
        XCTAssertEqual(
            (find(CatchDevReporterAccessibility.message, in: back.view) as? UITextView)?.text, "The list jumps",
            "the note survives"
        )
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(0), in: back.view), "and the screenshot")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(1), in: back.view), "but not the empty recording")
    }
}
