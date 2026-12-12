import XCTest
@_spi(CatchDevTesting) import CatchDev

/// `CatchDev.reset()` while the reporter is open: a session that expired while the user was
/// writing, say. The reporter closes, on the main thread, and nothing in it is sent. Before
/// 0.1.6 it stayed open with the previous user's note, and Send would have delivered it.
///
/// Never at the cost of the app's own screens: closing a presented view controller takes what
/// is over it along, so a reporter the app has covered is emptied instead, and one already
/// closing is left to close.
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

    // MARK: - The app's own screens stay

    /// The app shows a screen over the open reporter as it signs its user out, and calls
    /// `reset()`. Closing the reporter would take that screen along, so the reporter stays
    /// under it, emptied.
    private func assertAScreenTheAppShowsOverTheReporterSurvivesReset(
        _ screen: UIViewController, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try message(in: reporter).text = "Alice's note"
        // Shown the way an app shows one: on its top view controller, which is the reporter.
        try XCTUnwrap(UIApplication.cdv_topViewController(), file: file, line: line).present(screen, animated: false)
        spin(until: { screen.view.window != nil })
        XCTAssertNotNil(screen.view.window, "precondition: the app's screen is up", file: file, line: line)

        CatchDev.reset()

        spin(until: { false }, timeout: 1)
        XCTAssertNotNil(screen.view.window, "the app's screen stays", file: file, line: line)
        let container = try XCTUnwrap(
            host.presentedViewController as? UINavigationController, "the reporter stays under it", file: file, line: line
        )
        let emptied = try XCTUnwrap(container.topViewController, file: file, line: line)
        XCTAssertEqual(
            try message(in: emptied).text, "",
            "emptied: the note is gone (over the container: \(String(describing: container.presentedViewController)); "
                + "over the reporter: \(String(describing: emptied.presentedViewController)); "
                + "the app's screen presented by: \(String(describing: screen.presentingViewController)))",
            file: file, line: line
        )
    }

    func testTheAppsSignInShownOverTheReporterStaysAndTheReporterUnderItIsEmptied() throws {
        try assertAScreenTheAppShowsOverTheReporterSurvivesReset(UIViewController())
    }

    func testTheAppsSignedOutAlertShownOverTheReporterStays() throws {
        let alert = UIAlertController(title: "Signed out", message: "Your session expired.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        try assertAScreenTheAppShowsOverTheReporterSurvivesReset(alert)
    }

    /// The reporter is emptied where it is, under the app's screen, while a file the previous
    /// user picked is still being read: the file doesn't land in the emptied form, and the
    /// capture of the screen goes too.
    func testAFileStillBeingReadDoesNotLandInTheEmptiedReporter() throws {
        let host = showHostScreen()
        let container = try XCTUnwrap(try openReporter(over: host) as? UINavigationController)
        let reporter = try XCTUnwrap(container.topViewController)
        XCTAssertNotNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "precondition: a screenshot")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("catchdev-\(UUID().uuidString).txt")
        try Data("alice's file".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let signIn = UIViewController()
        reporter.present(signIn, animated: false)
        spin(until: { signIn.view.window != nil })

        CatchDevReporterTesting.pick(file, in: reporter) // read in the background
        CatchDev.reset()                                 // before it lands

        spin(until: { false }, timeout: 1)
        XCTAssertNotNil(signIn.view.window, "the app's screen stays")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "no screenshot, no file")
        XCTAssertEqual(try message(in: reporter).text, "")
    }

    /// The README's order: `reset()`, then the app presents its sign-in on its top view
    /// controller, found the way UIKit-aware lookups (and the SDK's own) do it: skipping a view
    /// controller on its way out. The sign-in lands on the app's own screen. (UIKit can keep the
    /// closing reporter as `presentedViewController` for a moment, so a lookup that doesn't skip
    /// it can still find it: the README says to skip it.)
    func testAfterResetTheAppsSignInLandsOnTheAppsOwnScreen() throws {
        let host = showHostScreen()
        _ = try openReporter(over: host)

        CatchDev.reset()
        let top = try XCTUnwrap(UIApplication.cdv_topViewController())
        let signIn = UIViewController()
        top.present(signIn, animated: false)

        spin(until: { signIn.view.window != nil })
        XCTAssertTrue(host.presentedViewController === signIn, "the sign-in is on the app's screen")
        XCTAssertNotNil(signIn.view.window, "and on screen")
    }

    /// The reporter was opened over one of the app's modal screens, and the user closes it. A
    /// `reset()` while it slides out leaves the app's screen alone: the reporter is on its way
    /// out already. Dismissing again took the app's modal along.
    func testResetWhileTheReporterSlidesOutOverTheAppsModalLeavesTheModal() throws {
        let host = showHostScreen()
        let modal = UIViewController()
        modal.modalPresentationStyle = .fullScreen
        host.present(modal, animated: false)
        spin(until: { modal.view.window != nil })
        let reporter = try openReporter(over: modal)
        let close = try XCTUnwrap(find(CatchDevReporterAccessibility.close, in: reporter.view) as? UIButton)

        close.sendActions(for: .touchUpInside) // the reporter starts to slide out
        CatchDev.reset()

        spin(until: { modal.presentedViewController == nil })
        spin(until: { false }, timeout: 0.5)
        XCTAssertTrue(host.presentedViewController === modal, "the app's modal stays")
        XCTAssertNotNil(modal.view.window)
    }

    /// The app shows its "signed out" alert as the reporter is still sliding in, and calls
    /// `reset()`. The reporter waited for its slide-in to end through UIKit's transition
    /// coordinator, which at the end of a transition takes the request and never calls back:
    /// the reporter stayed open with the previous user's note. Now it is looked at again until
    /// it is in, then emptied under the app's alert.
    func testResetAsTheAppShowsAnAlertOverAReporterStillSlidingInEmptiesIt() throws {
        let host = showHostScreen()
        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController, "the reporter did not open")
        try message(in: reporter).text = "Alice's note"
        let alert = UIAlertController(title: "Signed out", message: "Your session expired.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        try XCTUnwrap(UIApplication.cdv_topViewController()).present(alert, animated: false)

        CatchDev.reset()

        func emptied() -> Bool {
            guard let shown = (host.presentedViewController as? UINavigationController)?.topViewController else { return false }
            return (try? message(in: shown).text) == ""
        }
        spin(until: { emptied() && alert.view.window != nil }, timeout: 5)
        XCTAssertTrue(emptied(), "the reporter is emptied: the note is gone")
        XCTAssertNotNil(alert.view.window, "and the app's alert stays")
    }

    // MARK: - Nothing of the previous user's is left in an emptied reporter

    /// The user is annotating the screenshot when the app shows its sign-in over the annotate
    /// screen and calls `reset()`. The annotate screen keeps a copy of the screenshot of its
    /// own, and it kept it: once the sign-in went, the previous user's screen was the first
    /// thing the next user saw. Now it lets go of it, and Done on it puts nothing back.
    func testResetUnderTheAppsSignInLetsGoOfTheScreenshotOnTheAnnotateScreen() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        try XCTUnwrap(find(CatchDevReporterAccessibility.toolScreenshot, in: reporter.view) as? UIControl)
            .sendActions(for: .touchUpInside)
        spin(until: { reporter.presentedViewController?.isBeingPresented == false })
        let annotate = try XCTUnwrap(reporter.presentedViewController, "the Screenshot tool opens the annotate screen")
        let screenshot = try XCTUnwrap(find(CatchDevReporterAccessibility.screenshot, in: annotate.view) as? UIImageView)
        XCTAssertNotNil(screenshot.image, "precondition: the annotate screen shows the screenshot")
        let signIn = try showTheAppsSignIn()
        XCTAssertTrue(annotate.presentedViewController === signIn, "precondition: the sign-in is over the annotate screen")

        CatchDev.reset()

        spin(until: { screenshot.image == nil })
        XCTAssertNil(screenshot.image, "the annotate screen lets go of the screenshot")
        XCTAssertNotNil(signIn.view.window, "the app's sign-in stays")
        signIn.dismiss(animated: false)
        spin(until: { signIn.view.window == nil })
        try XCTUnwrap(find(CatchDevReporterAccessibility.annotateDone, in: annotate.view) as? UIControl)
            .sendActions(for: .touchUpInside)
        spin(until: { annotate.view.window == nil })
        XCTAssertNil(annotate.view.window, "Done closes it")
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "and puts nothing in the reporter")
        XCTAssertEqual(try message(in: reporter).text, "")
    }

    /// The name of the screen the reporter was opened on goes with the report. An emptied
    /// reporter kept it, so the next user's report would have named the previous user's screen.
    func testAnEmptiedReporterForgetsTheScreenItWasOpenedOn() throws {
        let host = showHostScreen()
        host.title = "Alice's orders"
        let reporter = try openReporter(over: host)
        XCTAssertEqual(CatchDevReporterTesting.screenName(of: reporter), "Alice's orders", "precondition")
        try message(in: reporter).text = "Alice's note"
        _ = try showTheAppsSignIn()

        CatchDev.reset()

        spin(until: { (try? self.message(in: reporter).text) == "" })
        XCTAssertEqual(try message(in: reporter).text, "", "precondition: emptied")
        XCTAssertNil(CatchDevReporterTesting.screenName(of: reporter), "no screen goes with its next report")
    }

    /// A reporter back from a recording kept the draft it was restored from, the recording
    /// included, until it closed: after `reset()` emptied it, and after the user removed the
    /// recording. It lets go of it once the draft is in the form.
    func testAReporterBackFromARecordingKeepsNoCopyOfItsDraftAndAnEmptiedOneNothing() throws {
        let host = showHostScreen()
        try startRecording(from: host, note: "Alice's note")
        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        spin(until: { host.presentedViewController?.isBeingPresented == false })
        let reporter = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        XCTAssertEqual(try message(in: reporter).text, "Alice's note", "precondition: the draft is back")
        XCTAssertFalse(CatchDevReporterTesting.holdsRestoredDraft(reporter), "the form holds the draft, and only the form")
        _ = try showTheAppsSignIn()

        CatchDev.reset()

        spin(until: { (try? self.message(in: reporter).text) == "" })
        XCTAssertEqual(try message(in: reporter).text, "", "emptied")
        XCTAssertFalse(CatchDevReporterTesting.holdsRestoredDraft(reporter))
        XCTAssertNil(find(CatchDevReporterAccessibility.attachment(0), in: reporter.view), "no screenshot, no recording")
    }

    // MARK: - Timing

    /// The sign-out can come while the reporter is still sliding in. It is emptied once it is
    /// in, not closed: the app may already have asked to show a screen of its own over it, which
    /// UIKit holds until the slide-in ends, and a close then would take that screen along.
    func testResetWhileTheReporterIsStillOpeningEmptiesItOnceItIsIn() throws {
        let host = showHostScreen()
        CatchDev.presentReporter()
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.message, in: $0.view) != nil } ?? false
        })
        let reporter = try XCTUnwrap(host.presentedViewController)
        XCTAssertTrue(reporter.isBeingPresented, "precondition: the reporter is still sliding in")
        try message(in: reporter).text = "Alice's note"

        CatchDev.reset()

        func emptied() -> Bool {
            guard let shown = (host.presentedViewController as? UINavigationController)?.topViewController else { return false }
            return (try? message(in: shown).text) == ""
        }
        spin(until: emptied)
        XCTAssertTrue(emptied(), "the reporter is emptied once it is in: the note is gone")
    }

    /// The sign-out can come before the reporter is up at all: it takes its screenshot a couple of frames
    /// of the screen after it is asked for, once the screen shows what the app has just changed. A
    /// reporter still waiting for those frames doesn't open after `reset()`.
    func testResetWhileTheReporterWaitsToTakeItsScreenshotKeepsItFromOpening() throws {
        let host = showHostScreen()

        CatchDev.presentReporter()
        // Right after the reporter's own work on the main queue, which leaves it waiting for the screen.
        DispatchQueue.main.async { CatchDev.reset() }

        // Long enough for the reporter, had it gone on, to be presented.
        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "the reporter doesn't open")
        _ = try openReporter(over: host) // and the next one does
    }

    /// Or in the same turn of the main thread as the ask, right after it, before the reporter has
    /// done anything at all.
    func testResetInTheTurnThatAsksForTheReporterKeepsItFromOpening() throws {
        let host = showHostScreen()

        CatchDev.presentReporter()
        CatchDev.reset()

        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "the reporter doesn't open")
        _ = try openReporter(over: host) // and the next one does
    }

    /// Or on another thread, over before the main thread gets to the reporter.
    func testResetOnAnotherThreadBeforeTheReporterStartsKeepsItFromOpening() throws {
        let host = showHostScreen()

        CatchDev.presentReporter()
        // The main thread waits here without running its queue, where the reporter's work is.
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            CatchDev.reset()
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success, "precondition: reset() returned")

        spin(until: { host.presentedViewController != nil }, timeout: 1.5)
        XCTAssertNil(host.presentedViewController, "the reporter doesn't open")
        _ = try openReporter(over: host) // and the next one does
    }

    /// While a masked view moves, the reporter waits for it to stop, a second at most: a sign-out in that
    /// time keeps it from opening too.
    func testResetWhileTheReporterWaitsForAMovingMaskedViewKeepsItFromOpening() throws {
        let host = showHostScreen()
        let moving = UIView(frame: CGRect(x: 0, y: 200, width: 80, height: 80))
        moving.backgroundColor = .red
        host.view.addSubview(moving)
        CatchDev.mask(moving)
        defer { CatchDev.unmask(moving) }
        UIView.animate(withDuration: 0.8, delay: 0, options: .curveLinear, animations: { moving.frame.origin.x = 200 })

        CatchDev.presentReporter()
        // Well after the two frames the reporter waits for when nothing moves, with the view still moving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { CatchDev.reset() }

        spin(until: { host.presentedViewController != nil }, timeout: 2)
        XCTAssertNil(host.presentedViewController, "the reporter doesn't open")
        moving.layer.removeAllAnimations()
        _ = try openReporter(over: host) // and the next one does
    }
}
