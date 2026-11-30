import XCTest
@_spi(CatchDevTesting) import CatchDev

/// `CatchDev.reset()` while the reporter is away for a screen recording. Tapping Record closes
/// the reporter so the app can be recorded, and its draft (the note, the choices made, the
/// attachments) is kept until the recording is in. That draft belongs to whoever wrote it. A
/// sign-out at that moment drops it with the recording: a recording still running is stopped
/// and its file deleted, and the reporter does not come back. The next reporter opens empty.
final class RecordFlowResetTests: ReporterTestCase {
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

    /// The sign-out comes in the same moment as the tap on Record, while the recorder is still
    /// starting. When the recorder reports in, the start is undone: no recording is left
    /// running with a Stop control and nobody's draft, and nothing reopens.
    func testResetAsRecordIsTappedLeavesNoRecordingRunning() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = "Alice's note"
        let record = try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)

        record.sendActions(for: .touchUpInside) // the recorder is starting
        CatchDev.reset()                        // in the same moment

        spin(until: { false }, timeout: 1)
        XCTAssertFalse(CatchDevReporterTesting.isRecordingScreen, "no recording left running")
        XCTAssertNil(stopControl(), "and no Stop control")
        XCTAssertFalse(CatchDevReporterTesting.isRecordFlowInProgress)
        XCTAssertNil(CatchDevReporterTesting.heldDraftNote)
        spin(until: { recordingFiles().isEmpty })
        XCTAssertEqual(recordingFiles(), [], "what the recorder wrote is deleted")
        assertTheReporterDoesNotComeBack(over: host)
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
