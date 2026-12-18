import XCTest
@_spi(CatchDevTesting) @testable import CatchDev

/// The trace of the screen that is showing (`CatchDev.traceparent()`), in a UIKit app. The view
/// controller tracker feeds the trail of visited screens, and each screen the trail adds after the
/// first starts a trace. The reporter takes the trace of the screen it opens on, and the report it sends carries
/// that one.
///
/// The example app sends to an address where nothing answers, so a report sent here waits in the
/// SDK's outbox, where the test reads it.
final class ScreenTraceTests: ReporterTestCase {
    private let home = TracedHomeViewController()
    private lazy var navigation = UINavigationController(rootViewController: home)

    override func setUp() {
        super.setUp()
        // Each step goes on from the one before it.
        continueAfterFailure = false
    }

    func testEachScreenThatAppearsHasATraceAndItsBreadcrumbCarriesIt() {
        show(navigation)
        waitForTrail(["TracedHomeViewController"])
        let first = currentTrace()
        XCTAssertEqual(crumbTraces, [first], "the first screen's breadcrumb carries the trace that is current")

        navigation.pushViewController(TracedDetailViewController(), animated: false)
        waitForTrail(["TracedHomeViewController", "TracedDetailViewController"])
        let second = currentTrace()
        XCTAssertNotEqual(second, first, "a new screen, a new trace")
        XCTAssertEqual(crumbTraces, [first, second])

        navigation.popViewController(animated: false)
        waitForTrail(["TracedHomeViewController", "TracedDetailViewController", "TracedHomeViewController"])
        let third = currentTrace()
        XCTAssertFalse([first, second].contains(third), "going back is a visit of its own")
        XCTAssertEqual(crumbTraces, [first, second, third])
    }

    /// The first screen loads what it shows in `viewDidLoad`, before the trail adds it. Its
    /// breadcrumb takes the trace those requests carried, so a report from it is linked to the
    /// errors they met on the server.
    func testTheFirstScreensFirstRequestsCarryTheTraceOfItsBreadcrumb() {
        let loading = LoadingViewController()
        show(loading)
        waitForTrail(["LoadingViewController"])
        XCTAssertNotNil(loading.traceOfItsFirstRequest, "precondition: it asked as it loaded")
        XCTAssertEqual(crumbTraces, [loading.traceOfItsFirstRequest])
        XCTAssertEqual(currentTrace(), loading.traceOfItsFirstRequest)
    }

    /// The reporter is a screen of the SDK's, and the trail leaves it out. When it closes, the
    /// app's screen appears again: the same screen, which the trail doesn't add twice.
    func testTheReporterTakesTheTraceOfItsScreenAndStartsNone() throws {
        let host = AppearanceCountingViewController()
        show(host)
        waitForTrail(["AppearanceCountingViewController"])
        let trace = currentTrace()

        let reporter = try openReporter(over: host)
        XCTAssertEqual(CatchDevReporterTesting.traceId(of: reporter), trace, "the reporter holds its screen's trace")
        settle()
        XCTAssertEqual(currentTrace(), trace, "the reporter's own screens start no trace")

        let appearances = host.appearances
        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil && host.appearances > appearances })
        XCTAssertGreaterThan(host.appearances, appearances, "precondition: the app's screen appeared again")
        settle()
        XCTAssertEqual(CatchDevReporterTesting.breadcrumbs, ["AppearanceCountingViewController"], "not added twice")
        XCTAssertEqual(currentTrace(), trace, "and starts no trace")
    }

    /// A page sheet leaves the screen under it in the window, so closing it shows nothing new: the
    /// trail keeps the sheet as its newest screen, and the reporter opened next takes the sheet's
    /// trace. The reporter fills the window, so closing it makes the screen under appear again: the
    /// trail records that screen, and a new trace starts.
    func testClosingTheReporterRecordsTheScreenUnderASheetThatClosed() throws {
        let host = AppearanceCountingViewController()
        show(host)
        waitForTrail(["AppearanceCountingViewController"])
        let hostTrace = currentTrace()

        let sheet = TracedDetailViewController()
        sheet.modalPresentationStyle = .pageSheet
        host.present(sheet, animated: false)
        waitForTrail(["AppearanceCountingViewController", "TracedDetailViewController"])
        let sheetTrace = currentTrace()
        XCTAssertNotEqual(sheetTrace, hostTrace, "precondition: the sheet started a trace")

        let appearances = host.appearances
        sheet.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })
        settle()
        XCTAssertEqual(host.appearances, appearances, "precondition: the sheet left the screen under it in the window")
        XCTAssertEqual(CatchDevReporterTesting.breadcrumbs, ["AppearanceCountingViewController", "TracedDetailViewController"])
        XCTAssertEqual(currentTrace(), sheetTrace, "the screen under keeps the trace of what closed")

        let reporter = try openReporter(over: host)
        XCTAssertEqual(CatchDevReporterTesting.traceId(of: reporter), sheetTrace, "the reporter takes the trace that is current")

        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil && host.appearances > appearances })
        XCTAssertGreaterThan(host.appearances, appearances, "precondition: the screen under appeared again")
        waitForTrail(["AppearanceCountingViewController", "TracedDetailViewController", "AppearanceCountingViewController"])
        XCTAssertFalse([hostTrace, sheetTrace].contains(currentTrace()), "a visit of its own, with a trace of its own")
    }

    /// The user taps Record and goes to another screen, which starts a trace of its own, then taps
    /// Stop and sends. The report is about the screen the reporter first opened on, as its
    /// screenshot and its screen's name are.
    func testAReportSentAfterARecordingCarriesTheTraceOfWhenTheReporterFirstOpened() throws {
        show(navigation)
        waitForTrail(["TracedHomeViewController"])
        let opened = currentTrace()
        let note = "Trace \(UUID().uuidString)"
        try startRecording(from: navigation, note: note)

        navigation.pushViewController(TracedDetailViewController(), animated: false)
        waitForTrail(["TracedHomeViewController", "TracedDetailViewController"])
        let later = currentTrace()
        XCTAssertNotEqual(later, opened, "precondition: the screen the user went to has a trace of its own")

        try XCTUnwrap(stopControl(), "no Stop control").sendActions(for: .touchUpInside)
        spin(until: {
            self.navigation.presentedViewController
                .map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        spin(until: { self.navigation.presentedViewController?.isBeingPresented == false })
        let back = try XCTUnwrap(navigation.presentedViewController, "Stop should bring the reporter back")
        XCTAssertEqual(CatchDevReporterTesting.traceId(of: back), opened, "the reporter keeps the trace it opened in")

        try XCTUnwrap(find(CatchDevReporterAccessibility.send, in: back.view) as? UIButton)
            .sendActions(for: .touchUpInside)

        let report = try XCTUnwrap(queuedReport(withNote: note), "the report should be in the outbox")
        XCTAssertEqual(report.traceId, opened, "the report carries the trace of when the reporter first opened")
        XCTAssertEqual(report.breadcrumbs.map(\.screen), ["TracedHomeViewController", "TracedDetailViewController"])
        XCTAssertEqual(report.breadcrumbs.map(\.traceId), [opened, later], "and each screen of its trail its own")
    }

    /// `reset()` while the app's sign-in covers the reporter empties the reporter: the trace of
    /// the previous user's screen goes with the note.
    func testAnEmptiedReporterForgetsItsTrace() throws {
        let host = AppearanceCountingViewController()
        show(host)
        waitForTrail(["AppearanceCountingViewController"])
        let reporter = try openReporter(over: host)
        XCTAssertEqual(CatchDevReporterTesting.traceId(of: reporter), currentTrace(), "precondition")
        try message(in: reporter).text = "Alice's note"
        _ = try showTheAppsSignIn()

        CatchDev.reset()

        spin(until: { (try? self.message(in: reporter).text) == "" })
        XCTAssertEqual(try message(in: reporter).text, "", "precondition: emptied")
        XCTAssertNil(CatchDevReporterTesting.traceId(of: reporter), "no trace goes with its next report")
    }

    // MARK: - Helpers

    /// Make `root` the app's whole window, with an empty trail and a trace of its own.
    private func show(_ root: UIViewController) {
        spin(until: { false }, timeout: 0.05) // what an earlier test still had to record
        CatchDev.reset()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)
    }

    /// The trace id in `CatchDev.traceparent()`.
    private func currentTrace(file: StaticString = #filePath, line: UInt = #line) -> String {
        let parts = CatchDev.traceparent().split(separator: "-").map(String.init)
        XCTAssertEqual(parts.count, 4, "a traceparent has four parts", file: file, line: line)
        return parts.count == 4 ? parts[1] : ""
    }

    /// The trace each screen of the trail started, oldest first.
    private var crumbTraces: [String?] { CatchDev.shared.trailSnapshot.map(\.traceId) }

    /// Wait until the trail is `screens`, and see that it stays so.
    private func waitForTrail(_ screens: [String], file: StaticString = #filePath, line: UInt = #line) {
        spin(until: { CatchDevReporterTesting.breadcrumbs == screens })
        settle()
        XCTAssertEqual(CatchDevReporterTesting.breadcrumbs, screens, "the trail", file: file, line: line)
    }

    /// Long enough for the trail to add a screen that has appeared: it does so a turn later.
    private func settle() {
        spin(until: { false }, timeout: 0.4)
    }

    /// The report in the SDK's outbox whose note is `note`, read off the disk as the SDK wrote it.
    /// Only read: an outbox of the test's own would tidy away a folder the SDK is still writing.
    private func queuedReport(withNote note: String) -> FeedbackReport? {
        guard let directory = FeedbackOutbox.defaultDirectory() else { return nil }
        var found: FeedbackReport?
        spin(until: {
            let folders = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            )) ?? []
            found = folders.lazy
                .compactMap { try? Data(contentsOf: $0.appendingPathComponent("report.json")) }
                .compactMap { try? JSONDecoder().decode(FeedbackReport.self, from: $0) }
                .first { $0.message == note }
            return found != nil
        })
        return found
    }
}

private final class TracedHomeViewController: UIViewController {}
private final class TracedDetailViewController: UIViewController {}

/// Asks for a `traceparent` in `viewDidLoad`, as a screen does that loads what it shows.
private final class LoadingViewController: UIViewController {
    private(set) var traceOfItsFirstRequest: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        traceOfItsFirstRequest = CatchDev.traceparent().split(separator: "-").map(String.init)[1]
    }
}

/// Counts how many times it has appeared.
private final class AppearanceCountingViewController: UIViewController {
    private(set) var appearances = 0

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearances += 1
    }
}
