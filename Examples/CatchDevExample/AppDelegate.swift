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
        // Start the SDK BEFORE any scene connects: this installs the view-controller
        // tracker swizzle, so the very first screen's appearance is recorded.
        if let backend = RealBackend.fromEnvironment {
            // The same send a customer's app makes, to a real Catch backend. Wipe any outbox
            // a previous launch left so only this run's report goes out.
            CatchDev.resetPersistenceForTesting()
            CatchDev.start(apiKey: backend.key, endpoint: backend.endpoint)
            CatchDev.setUser(id: "e2e-user", email: nil)
            CatchDev.setMetadata(["e2eRun": backend.run])
            CatchDev.setEnvironment("e2e")
            return true
        }
        if ProcessInfo.processInfo.arguments.contains("-CatchDevUITest") {
            // Hermetic tests: wipe any outbox left by a previous test launch so a stale
            // queued report can't replay into this run.
            CatchDev.resetPersistenceForTesting()
            let port = MockFeedbackServer.shared.start()
            // Use 127.0.0.1 (not "localhost"): the latter is dual-stack, and happy-eyeballs
            // can open a second loopback connection that closes empty — which would report a
            // bogus (empty) request and clobber the debug probe mid-test.
            CatchDev.start(apiKey: "ck_uitest", endpoint: URL(string: "http://127.0.0.1:\(port)"))
        } else {
            // Paste your App access key from the catch.dev dashboard (App → API Keys).
            // For a local backend: endpoint: URL(string: "http://localhost:4000").
            CatchDev.start(apiKey: "ck_replace_me")
        }
        CatchDev.setEnvironment("development")
        return true
    }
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
