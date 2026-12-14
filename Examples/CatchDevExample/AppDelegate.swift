import UIKit
@_spi(CatchDevTesting) import CatchDev

/// UIKit entry point for the example app. Starts the SDK; the window and the tab/navigation
/// UI are built by ``SceneDelegate`` (the app uses the scene life cycle). Under
/// `-CatchDevUITest` it also starts the in-process mock server the UI tests send to, unless
/// the launch environment names a real backend (``RealBackend``).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let backend = RealBackend.fromEnvironment
        if LaunchSwitch.uiTest.isOn || backend != nil {
            // Before `start`: its flush can deliver a report an earlier launch left queued,
            // and the UI tests read that outcome from the debug probe.
            CatchDev.onFeedbackSent = { FeedbackSentLog.shared.record($0) }
            applyReporterSwitches()
            // Too early, before `start` and with no window to have a screen. It must do no harm.
            CatchDev.setScreen("Too early")
            // Hermetic tests: wipe any outbox left by a previous test launch so a stale
            // queued report can't replay into this run. The test of the queue itself
            // relaunches with the outbox kept.
            if !LaunchSwitch.keepOutbox.isOn {
                CatchDev.resetPersistenceForTesting()
            }
        } else if LaunchSwitch.screenRecording.isOn {
            // An ordinary run, on a real iPhone too: `-CatchDevScreenRecording` turns Record on,
            // with the real recorder, for the check that screen recording works on a device.
            CatchDev.isScreenRecordingEnabled = true
        }
        // Start the SDK BEFORE any scene connects: this installs the view-controller
        // tracker swizzle, so the very first screen's appearance is recorded.
        if let backend {
            // The same send a customer's app makes, to a real Catch backend.
            CatchDev.start(apiKey: backend.key, endpoint: backend.endpoint)
            CatchDev.setUser(id: "e2e-user", email: nil)
            CatchDev.setMetadata(["e2eRun": backend.run])
            CatchDev.setEnvironment("e2e")
            return true
        }
        if LaunchSwitch.uiTest.isOn {
            MockFeedbackServer.shared.configureFromLaunchArguments()
            let port = MockFeedbackServer.shared.start()
            // `-CatchDevSkipStart` leaves the SDK not started, as in an app that forgot the call.
            // Use 127.0.0.1 (not "localhost"): the latter is dual-stack, and happy-eyeballs
            // can open a second loopback connection that closes empty — which would report a
            // bogus (empty) request and clobber the debug probe mid-test.
            let start = { CatchDev.start(apiKey: "ck_uitest", endpoint: URL(string: "http://127.0.0.1:\(port)")) }
            if LaunchSwitch.skipStart.isOn {
                // `-CatchDevSkipStart` leaves the SDK not started, as in an app that forgot the call.
            } else if LaunchSwitch.keyboardUp.isOn {
                // An app that starts the SDK late: here once its keyboard is up, so that the test
                // of the hint under a keyboard doesn't depend on which of the two is quicker.
                var observer: NSObjectProtocol?
                observer = NotificationCenter.default.addObserver(
                    forName: UIResponder.keyboardDidShowNotification, object: nil, queue: .main
                ) { _ in
                    guard let token = observer else { return }
                    NotificationCenter.default.removeObserver(token)
                    observer = nil
                    start()
                    CatchDev.setEnvironment("development")
                }
            } else {
                start()
            }
        } else if AppDelegate.hostsUnitTests {
            // The app is only the host of a unit-test bundle. It is started as an app is, with
            // an endpoint on this device where nothing listens: no test, and nothing the SDK
            // does by itself at a start (asking for the hint's config), can send anything to
            // catch.dev.
            CatchDev.start(apiKey: "ck_unit_tests", endpoint: AppDelegate.nowhere)
        } else {
            // For a local backend: endpoint: URL(string: "http://localhost:4000").
            // Until the key below is a real one the SDK is not started: with a key the server
            // doesn't know, every request it makes would be refused there.
            guard AppDelegate.accessKey != AppDelegate.placeholderKey else {
                print("CatchDev example: not started. Paste your app's access key into AppDelegate.accessKey.")
                return true
            }
            CatchDev.start(apiKey: AppDelegate.accessKey)
        }
        CatchDev.setEnvironment("development")
        return true
    }

    /// Paste your App access key from the catch.dev dashboard (App → API Keys).
    static let accessKey = "ck_replace_me"
    static let placeholderKey = "ck_replace_me"

    /// Whether Xcode launched the app to run a unit-test bundle inside it.
    static var hostsUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// The discard port on this device.
    static let nowhere = URL(string: "http://127.0.0.1:9")

    /// Reporter options a UI test turns on for its launch. Each is off in the app as shipped.
    private func applyReporterSwitches() {
        if LaunchSwitch.contactField.isOn { CatchDev.isContactFieldEnabled = true }
        if LaunchSwitch.noScreenshot.isOn { CatchDev.isScreenshotAttachmentEnabled = false }
        if LaunchSwitch.noShake.isOn { CatchDev.isShakeToReportEnabled = false }
        if LaunchSwitch.screenshotFails.isOn { CatchDevReporterTesting.screenshotsFail = true }
        if LaunchSwitch.screenRecording.isOn { CatchDev.isScreenRecordingEnabled = true }
        if LaunchSwitch.noShakeHint.isOn { CatchDev.isShakeHintEnabled = false }
        if let days = LaunchSwitch.shakeHintInterval { CatchDev.shakeHintIntervalDays = days }
        if let seconds = LaunchSwitch.shakeHintStay { CatchDevReporterTesting.shakeHintStay = seconds }
    }
}

/// Launch arguments the UI tests pass to put the app in the state a test needs. The mock
/// server reads three more, each followed by a value: `-CatchDevMockReportStatus <status>`,
/// `-CatchDevMockRefusals <count>` and `-CatchDevMockHint <answer>` (see `MockFeedbackServer`).
enum LaunchSwitch: String {
    /// The app is under a UI test: mock server (or the real backend in the environment),
    /// debug probe, a clean outbox.
    case uiTest = "-CatchDevUITest"
    /// Keep what a previous launch left on disk, as a real relaunch does: the reports in the
    /// outbox, and the "Shake to Report" hint's config and when it was last shown.
    case keepOutbox = "-CatchDevKeepOutbox"
    /// Don't call `CatchDev.start`.
    case skipStart = "-CatchDevSkipStart"
    /// `CatchDev.isContactFieldEnabled = true`.
    case contactField = "-CatchDevContactField"
    /// `CatchDev.isScreenshotAttachmentEnabled = false`.
    case noScreenshot = "-CatchDevNoScreenshot"
    /// `CatchDev.isShakeToReportEnabled = false`.
    case noShake = "-CatchDevNoShake"
    /// The screen can't be captured: its snapshot comes out incomplete (`drawHierarchy` false).
    case screenshotFails = "-CatchDevScreenshotFails"
    /// `CatchDev.isScreenRecordingEnabled = true`: the reporter offers Record.
    case screenRecording = "-CatchDevScreenRecording"
    /// The whole window is one SwiftUI screen (``SwiftUIHomeView``) instead of the UIKit tabs.
    case swiftUIHost = "-CatchDevSwiftUIHost"
    /// The mock server keeps its answer to a report back until the reporter has been left.
    case mockHoldsReport = "-CatchDevMockHoldsReport"
    /// `CatchDev.reset()` each time the app comes back to the foreground (``SceneDelegate``), as
    /// an app does that signs out a session found to have expired.
    case signOutOnReturn = "-CatchDevSignOutOnReturn"
    /// `CatchDev.isShakeHintEnabled = false`.
    case noShakeHint = "-CatchDevNoShakeHint"
    /// The app has a tap recognizer on its window that closes the keyboard (``HostStates``).
    case windowTap = "-CatchDevWindowTap"
    /// The app opens with a text field being typed in: the keyboard is up (``HostStates``).
    case keyboardUp = "-CatchDevKeyboardUp"
    /// The app has a button of its own in the bottom trailing corner, where the hint rests (HostStates).
    case cornerButton = "-CatchDevCornerButton"

    /// `-CatchDevShakeHintInterval <days>`: `CatchDev.shakeHintIntervalDays`.
    static var shakeHintInterval: Int? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-CatchDevShakeHintInterval"),
              arguments.indices.contains(index + 1) else { return nil }
        return Int(arguments[index + 1])
    }

    /// `-CatchDevShakeHintStay <seconds>`: how long the "Shake to Report" hint stays up. For UI
    /// tests only, through the SDK's testing hooks (`CatchDevReporterTesting`), which are no part
    /// of its API: an app can't change how long the hint stays.
    static var shakeHintStay: TimeInterval? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-CatchDevShakeHintStay"),
              arguments.indices.contains(index + 1) else { return nil }
        return TimeInterval(arguments[index + 1])
    }

    var isOn: Bool { ProcessInfo.processInfo.arguments.contains(rawValue) }
}

/// A real Catch backend to send to instead of the mock server. The monorepo's SDK e2e job
/// starts one locally and passes it to `RealBackendUITests`, which hands it to the app in
/// its launch environment: `CATCH_E2E_ENDPOINT`, `CATCH_E2E_KEY` and `CATCH_E2E_RUN` (an id
/// the job looks for in what the backend stored).
struct RealBackend {
    let endpoint: URL
    let key: String
    let run: String

    static var fromEnvironment: RealBackend? {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["CATCH_E2E_ENDPOINT"].flatMap(URL.init(string:)),
              let key = environment["CATCH_E2E_KEY"], !key.isEmpty else { return nil }
        return RealBackend(endpoint: endpoint, key: key, run: environment["CATCH_E2E_RUN"] ?? "")
    }
}

/// What `CatchDev.onFeedbackSent` has reported since launch, kept for the debug probe: the
/// handler can fire before the probe is on screen (a queued report delivered at launch).
/// Main thread only, which is where the SDK calls the handler.
final class FeedbackSentLog {
    static let shared = FeedbackSentLog()

    /// One line per call, oldest first: `success <id>` or `failure <error>`.
    private(set) var outcomes: [String] = []
    var onChange: (() -> Void)?

    func record(_ result: Result<String, Error>) {
        switch result {
        case .success(let id): outcomes.append("success \(id)")
        case .failure(let error): outcomes.append("failure \(error)")
        }
        onChange?()
    }
}
