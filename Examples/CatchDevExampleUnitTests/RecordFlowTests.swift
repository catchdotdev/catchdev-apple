import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The Record flow while the screen is being recorded: the reporter is away, a floating Stop
/// control is up, and the app underneath is what gets recorded, so it has to stay usable.
final class RecordFlowTests: ReporterTestCase {
    /// The Stop control takes the touches that land on it and the app gets every other one.
    /// Until 0.1.6 the control's window took them all.
    func testOnlyTheStopControlTakesTouchesWhileRecording() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "A note")
        let stop = try XCTUnwrap(stopControl())
        let window = try XCTUnwrap(stop.window)
        window.layoutIfNeeded()

        let onTheControl = stop.convert(CGPoint(x: stop.bounds.midX, y: stop.bounds.midY), to: window)
        XCTAssertTrue(window.hitTest(onTheControl, with: nil)?.isDescendant(of: stop) == true, "the Stop control takes its taps")
        let elsewhere = CGPoint(x: window.bounds.midX, y: window.bounds.maxY - 80)
        XCTAssertNil(window.hitTest(elsewhere, with: nil), "a tap anywhere else is the app's")
    }

    /// A shake, or the app calling `presentReporter()`, while the screen is recorded is ignored:
    /// the reporter is away on purpose, and Stop brings it back with the note and the recording.
    /// A shake used to reopen the draft without the recording, and the clip, with no draft left
    /// to join, was lost.
    func testAShakeWhileRecordingIsIgnoredAndStopBringsTheReporterBackWithTheRecording() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Recorded on purpose")

        window?.motionEnded(.motionShake, with: nil)
        CatchDev.presentReporter()

        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "nothing opens while the screen is being recorded")
        XCTAssertEqual(CatchDevReporterTesting.heldDraftNote, "Recorded on purpose", "the draft waits for Stop")

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)

        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        XCTAssertEqual(try message(in: reporter).text, "Recorded on purpose")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(1), in: reporter.view), "with the recording")

        // The flow is over: the reporter opens on request again.
        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })
        spin(until: { false }, timeout: 0.3)
        _ = try openReporter(over: host)
    }

    /// The window the Stop control is in can go while the screen is recorded: an iPad window
    /// the user closes, a scene the system disconnects. The flow ends then, keeping the
    /// recording for the draft, and the next reporter opens with the note and the recording.
    /// The flow used to stay under way, and the reporter couldn't open again until `reset()`.
    func testWhenTheStopControlsSceneGoesTheFlowEndsAndTheNextReporterHasTheRecording() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Recorded, then the window closed")
        let scene = try XCTUnwrap(stopControl()?.window?.windowScene)

        NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)

        spin(until: { !CatchDevReporterTesting.isRecordFlowInProgress })
        XCTAssertFalse(CatchDevReporterTesting.isRecordFlowInProgress, "the flow is over")
        XCTAssertFalse(CatchDevReporterTesting.isRecordingScreen, "the recording is stopped")
        XCTAssertNil(stopControl(), "and its Stop control is gone")
        XCTAssertNil(host.presentedViewController, "nothing opens by itself")

        let reporter = try openReporter(over: host)
        XCTAssertEqual(try message(in: reporter).text, "Recorded, then the window closed")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(1), in: reporter.view), "with the recording")
    }

    /// Without a window scene to put the Stop control in (a reporter that isn't in a window),
    /// nothing could stop the recording, so it doesn't start: nothing records, nothing is held,
    /// and the reporter opens again as usual.
    func testWithNoSceneForTheStopControlRecordingDoesNotStart() throws {
        let host = showHostScreen()
        let reporter = CatchDevReporterTesting.makeReporter(attachments: 1, screenshot: true) // in no window
        reporter.loadViewIfNeeded()
        let record = try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)

        record.sendActions(for: .touchUpInside)

        spin(until: { false }, timeout: 0.5)
        XCTAssertFalse(CatchDevReporterTesting.isRecordingScreen)
        XCTAssertFalse(CatchDevReporterTesting.isRecordFlowInProgress)
        XCTAssertNil(CatchDevReporterTesting.heldDraftNote)
        XCTAssertNil(stopControl())
        XCTAssertEqual(recordingFiles(), [])
        _ = try openReporter(over: host)
    }

    /// The screen couldn't be captured, and the user records it instead. The reporter comes back
    /// with the recording and still no screenshot, so it still says so. The note used to vanish.
    func testTheNoScreenshotNoteIsStillThereAfterARecording() throws {
        CatchDevReporterTesting.screenshotsFail = true
        let host = showHostScreen()
        try startRecording(from: host, note: "No screenshot, so a recording")

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)

        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(0), in: $0.view) != nil } ?? false
        })
        let back = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        let note = try XCTUnwrap(find(CatchDevReporterAccessibility.screenshotUnavailable, in: back.view) as? UILabel)
        XCTAssertFalse(note.isHidden, "the reporter still says there is no screenshot")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(1), in: back.view), "the recording is the only attachment")
    }

    /// A screenshot the user removed is not one that couldn't be taken: no note, before or
    /// after a recording.
    func testAScreenshotTheUserRemovedGetsNoNoteAfterARecording() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try XCTUnwrap(find(CatchDevReporterAccessibility.attachmentRemove(0), in: reporter.view) as? UIButton)
            .sendActions(for: .touchUpInside)
        try message(in: reporter).text = "Without the screenshot"
        try XCTUnwrap(find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton)
            .sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController == nil && CatchDevReporterTesting.isRecordingScreen })

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)

        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(0), in: $0.view) != nil } ?? false
        })
        let back = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        let note = try XCTUnwrap(find(CatchDevReporterAccessibility.screenshotUnavailable, in: back.view) as? UILabel)
        XCTAssertTrue(note.isHidden)
    }

    /// The recorder finished, but its file couldn't be read. The reporter comes back with the
    /// note and without the clip, and says the recording couldn't be read. It used to say the
    /// recording was too large.
    func testARecordingThatCannotBeReadIsDroppedAndTheUserIsToldWhy() throws {
        CatchDevReporterTesting.stubRecordingCannotBeRead = true
        let host = showHostScreen()
        try startRecording(from: host, note: "The list jumps")

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)

        spin(until: { host.presentedViewController?.presentedViewController is UIAlertController })
        let back = try XCTUnwrap(host.presentedViewController, "the reporter should come back")
        let alert = try XCTUnwrap(back.presentedViewController as? UIAlertController, "the user should be told")
        XCTAssertEqual(alert.title, "Couldn’t attach")
        XCTAssertEqual(alert.message, "That recording couldn’t be read. Try recording again.")
        XCTAssertEqual(try message(in: back).text, "The list jumps", "the note survives")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(1), in: back.view), "and there is no clip")
    }

    /// The app turns Record off (`isScreenRecordingEnabled = false`) while the user is recording.
    /// The recording they started still finishes: Stop brings the reporter back with the note and
    /// the clip, which is theirs to send or remove. The reporter that comes back offers no Record,
    /// so nothing starts another.
    func testARecordingUnderWayWhenTheAppTurnsRecordOffKeepsItsClipAndNothingOffersAnother() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Recorded, then Record was turned off")

        CatchDev.isScreenRecordingEnabled = false
        XCTAssertTrue(CatchDevReporterTesting.isRecordingScreen, "the recording carries on")
        try XCTUnwrap(stopControl(), "the Stop control stays up").sendActions(for: .touchUpInside)

        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        let back = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        XCTAssertEqual(try message(in: back).text, "Recorded, then Record was turned off", "with the note")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(1), in: back.view), "and the clip")
        XCTAssertNil(find(CatchDevReporterAccessibility.toolRecord, in: back.view), "but no Record tool")
        XCTAssertNotNil(find(CatchDevReporterAccessibility.toolAttach, in: back.view), "Attach is still there")
    }

    /// The reporter reads the switch once, when it opens. When the app turns Record off while a
    /// reporter is open, that reporter's Record button still does what it shows: it records. Read
    /// live, the switch would leave a Record button that silently did nothing.
    func testRecordInAReporterThatOfferedItStillRecordsAfterTheAppTurnsItOff() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = "Offered, then turned off"
        CatchDev.isScreenRecordingEnabled = false

        let record = try XCTUnwrap(
            find(CatchDevReporterAccessibility.toolRecord, in: reporter.view) as? UIButton,
            "the open reporter keeps its Record tool"
        )
        record.sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController == nil && CatchDevReporterTesting.isRecordingScreen })
        XCTAssertTrue(CatchDevReporterTesting.isRecordingScreen, "the button records, as it shows")

        try XCTUnwrap(stopControl(), "the Stop control is up").sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController != nil })
        let back = try XCTUnwrap(host.presentedViewController, "Stop brings the reporter back")
        XCTAssertNil(find(CatchDevReporterAccessibility.toolRecord, in: back.view), "which offers no Record")
    }
}
