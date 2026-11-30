import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The Record flow while the screen is being recorded: the reporter is away, a floating Stop
/// control is up, and the app underneath is what gets recorded, so it has to stay usable.
final class RecordFlowTests: RecordFlowTestCase {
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
}
