import XCTest
@_spi(CatchDevTesting) import CatchDev

/// `CatchDev.reset()` while the reporter is away for a screen recording. Tapping Record closes
/// the reporter so the app can be recorded, and its draft (the note, the choices made, the
/// attachments) is kept until the recording is in. That draft belongs to whoever wrote it. A
/// sign-out at that moment drops it with the recording: a recording still running is stopped
/// and its file deleted, and the reporter does not come back. The next reporter opens empty.
///
/// The simulator has no ReplayKit, so the recorder is the stand-in the UI tests use too: it
/// starts at once and stops with a small file.
final class RecordFlowResetTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() {
        super.setUp()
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
        CatchDevReporterTesting.stubsScreenRecording = false
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    // MARK: - Helpers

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

    /// `CatchDev.presentReporter()` over `host`, once its form is on screen.
    private func openReporter(over host: UIViewController) throws -> UIViewController {
        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        return try XCTUnwrap(host.presentedViewController, "the reporter did not open")
    }

    private func message(in reporter: UIViewController) throws -> UITextView {
        try XCTUnwrap(find(CatchDevReporterAccessibility.message, in: reporter.view) as? UITextView)
    }

    /// Type `note` into a reporter over `host` and tap Record. Returns once the reporter has
    /// gone and the screen is being recorded.
    private func startRecording(from host: UIViewController, note: String) throws {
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
    private func stopControl() -> UIButton? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows where !window.isHidden {
            if let stop = find(CatchDevReporterAccessibility.recordStop, in: window) as? UIButton { return stop }
        }
        return nil
    }

    /// The recordings the recorder has written and nobody has deleted yet.
    private func recordingFiles() -> [URL] {
        let directory = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("catchdev-recording-") }.map { directory.appendingPathComponent($0) }
    }

    /// Long enough for the reporter, had anything asked for it to come back, to be presented.
    private func assertTheReporterDoesNotComeBack(over host: UIViewController, file: StaticString = #filePath, line: UInt = #line) {
        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "the reporter must not come back with the old draft", file: file, line: line)
    }

    private func assertTheNextReporterOpensEmpty(over host: UIViewController, file: StaticString = #filePath, line: UInt = #line) throws {
        let reporter = try openReporter(over: host)
        XCTAssertEqual(try message(in: reporter).text, "", "the next reporter must open empty", file: file, line: line)
        XCTAssertNotNil(
            find(CatchDevReporterAccessibility.attachment(0), in: reporter.view),
            "with a screenshot of the screen it opened on", file: file, line: line
        )
        XCTAssertNil(
            find(CatchDevReporterAccessibility.attachment(1), in: reporter.view),
            "and nothing else: no recording", file: file, line: line
        )
    }

    // MARK: - Tests

    func testResetWhileRecordingStopsItDeletesTheFileAndTheReporterDoesNotComeBack() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Alice's note")

        CatchDev.reset()

        XCTAssertNil(CatchDevReporterTesting.heldDraftNote, "the draft must be gone when reset() returns")
        XCTAssertFalse(CatchDevReporterTesting.isRecordingScreen, "the recording is stopped")
        XCTAssertNil(stopControl(), "and its Stop control is gone")
        spin(until: { recordingFiles().isEmpty })
        XCTAssertEqual(recordingFiles(), [], "the file the recorder wrote is deleted")
        assertTheReporterDoesNotComeBack(over: host)
        try assertTheNextReporterOpensEmpty(over: host)
    }

    /// Stop was tapped: the recording is being read off disk, to be added to the draft and the
    /// reporter brought back with both. A sign-out in that moment drops the clip on arrival.
    func testResetBetweenStopAndTheReportersReturnDropsTheClip() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Alice's note")
        let stop = try XCTUnwrap(stopControl())

        stop.sendActions(for: .touchUpInside)
        CatchDev.reset()

        XCTAssertNil(CatchDevReporterTesting.heldDraftNote)
        spin(until: { recordingFiles().isEmpty })
        XCTAssertEqual(recordingFiles(), [], "the recording's file is deleted")
        assertTheReporterDoesNotComeBack(over: host)
        XCTAssertNil(CatchDevReporterTesting.heldDraftNote, "and the clip did not land in a draft")
        try assertTheNextReporterOpensEmpty(over: host)
    }

    /// The recording is in, and the reporter hasn't come back for it (it can't when there is no
    /// screen to present over). The draft waits with the clip, for whoever opens the reporter
    /// next, unless the sign-out drops it.
    func testResetDropsADraftHeldWithItsRecording() throws {
        let host = showHostScreen()
        CatchDevReporterTesting.holdDraft(note: "Alice's note", recording: Data("alice's clip".utf8))
        XCTAssertEqual(CatchDevReporterTesting.heldDraftNote, "Alice's note", "precondition: a draft is held")

        CatchDev.reset()

        XCTAssertNil(CatchDevReporterTesting.heldDraftNote)
        try assertTheNextReporterOpensEmpty(over: host)
    }

    /// Without a sign-out the round trip is unchanged: Stop brings the reporter back with the
    /// note and the recording.
    func testWithoutAResetStopBringsTheReporterBackWithTheNoteAndTheRecording() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Alice's note")

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)

        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController, "the reporter should come back")
        XCTAssertEqual(try message(in: reporter).text, "Alice's note")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(1), in: reporter.view), "with the recording")
        XCTAssertNil(CatchDevReporterTesting.heldDraftNote, "the reporter took the draft")
        XCTAssertEqual(recordingFiles(), [], "the recording's file is read and deleted")
    }
}
