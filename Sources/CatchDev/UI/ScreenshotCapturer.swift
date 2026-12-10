#if canImport(UIKit)
import UIKit

/// Captures the current on-screen content of the active window as a `UIImage`, with a block
/// over each view the app masks (`ScreenshotMask`). Called at shake time, before the reporter
/// is presented, so the reporter UI is not part of the screenshot, and nobody sees the image
/// before its blocks are in it.
enum ScreenshotCapturer {
    /// Tests: drawing the window reports failure, as `drawHierarchy` does when part of the
    /// screen couldn't be drawn (`CatchDevReporterTesting.screenshotsFail`). Main thread.
    static var failsForTesting = false

    /// The screen, or `nil` when it couldn't be captured: there is no window to draw, or
    /// `drawHierarchy` says the snapshot is missing part of it. An incomplete snapshot is blank,
    /// or worse, so it is not a screenshot: the reporter says so instead of attaching it.
    static func capture() -> UIImage? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windowScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard
            let window = windowScene?.windows.first(where: { $0.isKeyWindow })
                ?? windowScene?.windows.first
        else { return nil }

        var drawn = false
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { context in
            // What moves on the screen goes on moving while the window is drawn, so where the masked
            // views are is looked up both before and after (`ScreenshotMask.blocks`).
            let before = ScreenshotMask.places(in: window)
            let start = CACurrentMediaTime()
            drawn = !failsForTesting && window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            let elapsed = CACurrentMediaTime() - start
            if drawn {
                ScreenshotMask.paint(ScreenshotMask.blocks(in: window, before: before, elapsed: elapsed), on: context.cgContext)
            }
        }
        return drawn ? image : nil
    }
}
#endif
