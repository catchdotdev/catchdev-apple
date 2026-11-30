import XCTest
@_spi(CatchDevTesting) import CatchDev

/// `CatchDev.reset()` while the reporter is open: a session that expired while the user was
/// writing, say. The reporter closes, on the main thread, and nothing in it is sent. Before
/// 0.1.6 it stayed open with the previous user's note, and Send would have delivered it.
final class ResetClosesTheReporterTests: ReporterTestCase {
    func testResetClosesAnOpenReporterAndTheNextOneOpensEmpty() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = "Alice's note"

        CatchDev.reset()

        spin(until: { host.presentedViewController == nil })
        XCTAssertNil(host.presentedViewController, "the reporter closes")
        let next = try openReporter(over: host)
        XCTAssertEqual(try message(in: next).text, "", "and the next one opens empty")
    }

    /// `reset()` is safe from any thread; the reporter is closed on the main one.
    func testResetFromABackgroundThreadClosesTheReporter() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = "Alice's note"

        let done = expectation(description: "reset() on a background thread")
        DispatchQueue.global().async {
            CatchDev.reset()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        spin(until: { host.presentedViewController == nil })
        XCTAssertNil(host.presentedViewController, "the reporter closes")
    }

    /// The sign-out can come while the reporter is still sliding in. UIKit ignores a dismissal
    /// asked for then, so the reporter closes once it is in.
    func testResetWhileTheReporterIsStillOpeningClosesItOnceItIsIn() throws {
        let host = showHostScreen()
        CatchDev.presentReporter()
        spin(until: { host.presentedViewController?.isBeingPresented == true })
        XCTAssertNotNil(host.presentedViewController, "precondition: the reporter is opening")

        CatchDev.reset()

        spin(until: { host.presentedViewController == nil })
        XCTAssertNil(host.presentedViewController, "the reporter closes")
    }
}
