import UIKit
import XCTest
@_spi(CatchDevTesting) @testable import CatchDev

/// Answers the request for the hint's config inside the test process.
final class HintConfigStub: URLProtocol {
    private static let lock = NSLock()
    private static var _requests = 0

    static var requests: Int {
        get { lock.lock(); defer { lock.unlock() }; return _requests }
        set { lock.lock(); defer { lock.unlock() }; _requests = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests += 1
        let body = ##"{"shakeHint":{"enabled":true,"cornerRadius":4,"backgroundColor":"#FF00FF","textColor":"#00FF00"}}"##
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The hint through the whole SDK, in the example app: from `start`, with an SDK of the test's
/// own (its own file, a clock the test moves, a server inside the process), to a hint in the key
/// window; when it comes again; and what keeps it away. How the hint looks and behaves once it
/// is asked for is in `ShakeHintViewTests`; its file and its requests are in the package's
/// `ShakeHintTests`.
final class ShakeHintFromStartTests: ReporterTestCase {
    private let presenter = ShakeHintPresenter.shared
    private var clockOffset: TimeInterval = 0
    private var folders: [URL] = []
    private var sdks: [CatchDev] = []
    private let day: TimeInterval = 24 * 60 * 60
    // Every SDK that is started takes the one shake detector and the one screen tracker for
    // itself. They are the app's own SDK's again after each test.
    private let appsShakeHandler = ShakeDetector.shared.onShake
    private let appsScreenHandler = ViewControllerTracker.shared.onAppear
    private let appIsActive = ShakeHintPresenter.shared.appIsActive

    override func setUp() {
        super.setUp()
        HintConfigStub.requests = 0
        presenter.seenAfter = 0.2
    }

    override func tearDown() {
        // Without its SDK, nothing a test left scheduled shows a hint in the next one.
        sdks = []
        ShakeDetector.shared.onShake = appsShakeHandler
        ViewControllerTracker.shared.onAppear = appsScreenHandler
        presenter.removeNow()
        presenter.appIsActive = appIsActive
        presenter.seenAfter = 1
        presenter.stay = 4
        presenter.reducesMotion = nil
        spin(until: { false }, timeout: CatchDev.shakeHintDelay + 0.3)
        presenter.removeNow()
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        super.tearDown()
    }

    // MARK: - Helpers

    private func newFile() -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("hint-\(UUID().uuidString)")
        folders.append(folder)
        return folder.appendingPathComponent("shake-hint.json")
    }

    /// An SDK of the test's own, started: its own hint file, the test's clock, the stub server.
    private func startSDK(file: URL? = nil, hintOn: Bool = true) -> (sdk: CatchDev, hint: ShakeHint) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HintConfigStub.self]
        let hint = ShakeHint(
            file: file ?? newFile(), client: ShakeHintClient(session: URLSession(configuration: configuration)),
            now: { [unowned self] in Date().addingTimeInterval(self.clockOffset) }
        )
        let sdk = CatchDev(client: FeedbackClient(), shakeHint: hint)
        sdks.append(sdk)
        if !hintOn { sdk.shakeHintIsOn = false }
        XCTAssertTrue(sdk.configure(apiKey: "ck_hosted", endpoint: URL(string: "https://hint.invalid")))
        return (sdk, hint)
    }

    /// The app comes to the front. `true` if a hint came; it is taken off again, unseen unless
    /// `seen`.
    private func activate(seen: Bool = true) -> Bool {
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: UIApplication.shared)
        spin(until: { self.presenter.isShowing }, timeout: CatchDev.shakeHintDelay + 1)
        let came = presenter.isShowing
        if came, seen { spin(until: { false }, timeout: ShakeHintPresenter.slide + presenter.seenAfter + 0.2) }
        presenter.removeNow()
        return came
    }

    private func closeReporter(over host: UIViewController) {
        guard let container = host.presentedViewController as? ReporterContainer else { return }
        spin(until: { !container.isBeingPresented }, timeout: 3)
        container.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil }, timeout: 3)
        container.reporter?.onClose?()
    }

    // MARK: - Tests

    /// The app that hosts these tests is started as an app is, and can send nothing to catch.dev:
    /// not a report, and not what the SDK asks by itself at a start.
    func testTheAppThatHostsTheseTestsSendsNothingToCatchDev() throws {
        let endpoint = try XCTUnwrap(CatchDev.shared.endpoint, "the example app starts the SDK")
        XCTAssertNotEqual(endpoint.host, Configuration.defaultEndpoint.host)
        XCTAssertEqual(endpoint.absoluteString, "http://127.0.0.1:9", "this device, where nothing listens")
    }

    /// start → the config is downloaded → about a second later the hint is in the key window →
    /// once it was in sight, it is not due again.
    func testFromStartToAHintThatWasSeen() {
        _ = showHostScreen()
        let began = Date()
        let (_, hint) = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing, "the hint comes once the config is in")
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.9, "about a second after")
        XCTAssertTrue(presenter.view?.superview === window, "in the key window")
        XCTAssertEqual(HintConfigStub.requests, 1)
        XCTAssertTrue(hint.isDue(intervalDays: 7), "as it appears it has not been seen yet")

        spin(until: { !hint.isDue(intervalDays: 7) }, timeout: 3)
        XCTAssertFalse(hint.isDue(intervalDays: 7), "in sight for a while: seen")
    }

    /// An app that has the hint off carries nothing that is there for the hint alone: `UIWindow`
    /// keeps its own `makeKeyAndVisible` (which `WindowOrder` replaces) through `start` and the
    /// moment a hint would have come. With the hint on, it is replaced as the hint is scheduled.
    func testWithTheHintOffUIWindowKeepsItsOwnMakeKeyAndVisible() throws {
        WindowOrder.uninstall()
        addTeardownBlock { WindowOrder.install() }
        let method = try XCTUnwrap(class_getInstanceMethod(UIWindow.self, #selector(UIWindow.makeKeyAndVisible)))
        let uiKits = method_getImplementation(method)
        _ = showHostScreen()

        _ = startSDK(hintOn: false)
        spin(until: { false }, timeout: CatchDev.shakeHintDelay + 0.3)
        XCTAssertFalse(presenter.isShowing, "precondition: the hint is off")
        XCTAssertEqual(method_getImplementation(method), uiKits, "with the hint off, UIKit's own")

        _ = startSDK()
        XCTAssertNotEqual(method_getImplementation(method), uiKits, "with the hint on, replaced")
    }

    /// The hint comes again after the interval, and not before.
    func testTheHintComesAgainAfterItsIntervalAndNotBefore() {
        _ = showHostScreen()
        _ = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing)
        spin(until: { false }, timeout: ShakeHintPresenter.slide + presenter.seenAfter + 0.2)
        presenter.removeNow()

        XCTAssertFalse(activate(), "not twice in 7 days")
        clockOffset += 6.9 * day
        XCTAssertFalse(activate(), "6.9 days")
        clockOffset += 0.2 * day
        XCTAssertTrue(activate(), "7.1 days")
        XCTAssertFalse(activate(), "and not again")
    }

    /// A hint that is cut short before anyone could read it comes again at the app's next return,
    /// three times in a launch at most, and in the next launch it is still due.
    func testAHintThatWasCutShortComesAgainThreeTimesAtMost() {
        _ = showHostScreen()
        let file = newFile()
        let (_, hint) = startSDK(file: file)
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing, "the first")
        presenter.removeNow() // cut short

        XCTAssertTrue(activate(seen: false), "the second")
        XCTAssertTrue(activate(seen: false), "the third")
        XCTAssertFalse(activate(seen: false), "no fourth in one launch")
        XCTAssertFalse(hint.isDue(intervalDays: 7))

        sdks = []
        let (_, relaunched) = startSDK(file: file)
        XCTAssertTrue(relaunched.isDue(intervalDays: 7), "nobody saw it: due in the next launch")
    }

    /// No hint over the open reporter, though the app comes to the front again with a hint due.
    func testNoHintComesOverTheOpenReporter() throws {
        let host = showHostScreen()
        let (sdk, _) = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing, "precondition: the hint is up")

        sdk.presentReporter()
        spin(until: { (host.presentedViewController as? ReporterContainer)?.reporter?.isViewLoaded == true })
        XCTAssertNotNil(host.presentedViewController as? ReporterContainer, "the reporter did not open")
        XCTAssertFalse(presenter.isShowing, "the reporter took the hint off")

        XCTAssertFalse(activate(), "it was cut short and is due: still none over the reporter")
        XCTAssertFalse(window?.subviews.contains { $0 is ShakeHintView } ?? false)
        closeReporter(over: host)
    }

    /// While the screen is recorded for a report, the app is what is recorded: no hint in it.
    func testNoHintComesWhileTheScreenIsRecordedForAReport() throws {
        let host = showHostScreen()
        let (sdk, hint) = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing, "precondition: the hint is up")
        presenter.removeNow() // cut short: still due
        XCTAssertTrue(hint.isDue(intervalDays: 7), "precondition")

        try startRecording(from: host, note: "Recording")
        // Asked at once, not a second after the app "became active": a recording can end by
        // itself in that second, on a simulator that has no recorder.
        XCTAssertTrue(CatchDevReporterTesting.isRecordFlowInProgress, "precondition")
        // The reporter that started the recording was the app's own SDK's. This test's SDK knew
        // of none, and may have shown its hint over it: that one is not what is asked here.
        presenter.removeNow()
        sdk.showShakeHintIfDue()
        XCTAssertFalse(presenter.isShowing, "none while the screen is recorded")
        XCTAssertTrue(hint.isDue(intervalDays: 7), "and it stays due")

        try XCTUnwrap(stopControl()).sendActions(for: .touchUpInside)
        spin(until: { host.presentedViewController != nil && !CatchDevReporterTesting.isRecordFlowInProgress })
    }

    /// The app is left during the second before the hint: its time comes while the app is away.
    /// It is not counted as shown, and comes at the return.
    func testAHintWhoseTimeCameWhileTheAppWasAwayComesAtTheReturn() {
        _ = showHostScreen()
        presenter.appIsActive = { false }
        let (_, hint) = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: CatchDev.shakeHintDelay + 1.5)
        XCTAssertFalse(presenter.isShowing, "none while the app is away")
        XCTAssertEqual(HintConfigStub.requests, 1, "precondition: the config is there")
        XCTAssertTrue(hint.isDue(intervalDays: 7), "and it is not counted as shown")

        presenter.appIsActive = { true }
        XCTAssertTrue(activate(), "the app is back: the hint comes")
    }

    /// A hint that was due while a keyboard was up comes when the keyboard is gone.
    func testAHintThatWaitedForAKeyboardComesWhenItIsGone() {
        _ = showHostScreen()
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        addTeardownBlock { NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil) }
        let (_, hint) = startSDK()
        spin(until: { self.presenter.isShowing }, timeout: CatchDev.shakeHintDelay + 1.5)
        XCTAssertFalse(presenter.isShowing, "none under a keyboard")
        XCTAssertEqual(HintConfigStub.requests, 1, "precondition: the config is there")
        XCTAssertTrue(hint.isDue(intervalDays: 7), "and it is not counted as shown")

        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        spin(until: { self.presenter.isShowing }, timeout: 5)
        XCTAssertTrue(presenter.isShowing, "the keyboard is gone: the hint comes")
    }
}
