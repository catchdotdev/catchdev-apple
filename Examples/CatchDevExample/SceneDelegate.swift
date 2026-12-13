import UIKit
import CatchDev

/// Builds the example app's window. Apps built with the iOS 27 SDK must adopt the scene life
/// cycle — the iOS 27 runtime refuses to launch one that doesn't ("UIScene life cycle is
/// required for apps built with this SDK") — so the window lives here, not in the app
/// delegate. The scene is declared in `UIApplicationSceneManifest` (see `project.yml`).
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var debugProbe: DebugProbeView?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        // The SDK was already started in `application(_:didFinishLaunchingWithOptions:)`,
        // which runs before any scene connects, so the view-controller tracker sees the very
        // first screen appear.
        let window = UIWindow(windowScene: windowScene)
        // `-CatchDevSwiftUIHost`: the window a SwiftUI app has, a hosting controller and
        // nothing of UIKit's on top of it.
        window.rootViewController = LaunchSwitch.swiftUIHost.isOn
            ? makeSwiftUIRoot()
            : RootTabBarController()
        window.makeKeyAndVisible()
        self.window = window
        HostStates.apply(to: window)

        if LaunchSwitch.uiTest.isOn {
            attachDebugProbe(to: window, mockServer: RealBackend.fromEnvironment == nil)
        }
    }

    /// `-CatchDevSignOutOnReturn`: sign out on every return to the foreground, as an app does
    /// that finds its user's session expired. A UI test signs out this way while the screen is
    /// being recorded.
    func sceneWillEnterForeground(_ scene: UIScene) {
        if LaunchSwitch.signOutOnReturn.isOn { CatchDev.reset() }
    }

    /// Puts what the SDK told the app (`onFeedbackSent`) where the UI tests can read it and,
    /// when the in-process mock server is the backend, what the SDK actually sent.
    private func attachDebugProbe(to window: UIWindow, mockServer: Bool) {
        let probe = DebugProbeView()
        probe.attach(to: window)
        probe.follow(FeedbackSentLog.shared)
        debugProbe = probe
        guard mockServer else { return }
        probe.setMockPort(MockFeedbackServer.shared.port)
        MockFeedbackServer.shared.onRequestReceived = { [weak probe] received in
            DispatchQueue.main.async {
                probe?.update(received)
            }
        }
        MockFeedbackServer.shared.onAnyRequest = { [weak probe] method, path in
            DispatchQueue.main.async {
                probe?.noteRequest(method: method, path: path)
            }
        }
        probe.noteHintConfigRequests()
    }
}
