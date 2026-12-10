#if canImport(UIKit)
import UIKit

/// Captures the current on-screen content of the active window as a `UIImage`, with a block
/// over each view the app masks (`ScreenshotMask`). Called as the reporter opens, before it is
/// presented, so the reporter UI is not part of the screenshot, and nobody sees the image
/// before its blocks are in it.
enum ScreenshotCapturer {
    /// Tests: drawing the window reports failure, as `drawHierarchy` does when part of the
    /// screen couldn't be drawn (`CatchDevReporterTesting.screenshotsFail`). Main thread.
    static var failsForTesting = false

    /// How many frames of the screen pass before the reporter takes its screenshot
    /// (``captureOnceShown(_:)``). The screen showed a change after one, in every test; the second
    /// is for a frame that comes late.
    static let framesBeforeCapture = 2

    /// The screenshot the reporter attaches, taken once the screen shows what the app has just
    /// changed. `done` gets it on the main thread, or `nil` as from ``capture()``. Main thread.
    ///
    /// The app can change a masked view in the turn of the run loop that opens the reporter, or
    /// just before it: hide it, remove it, move it. The screen shows the change a frame later, and
    /// a screenshot taken meanwhile shows the view whole, where its block no longer is. So the
    /// screenshot is taken in a frame of the screen, ``framesBeforeCapture`` frames from now.
    static func captureOnceShown(_ done: @escaping (UIImage?) -> Void) {
        ScreenFrames.wait(framesBeforeCapture) { done(capture()) }
    }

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

/// Calls back on the main thread once the screen has shown a number of frames: frames of the
/// display, counted by a display link at 60 a second. In the background, where the screen shows
/// none, after a fifth of a second instead.
private final class ScreenFrames: NSObject {
    private var left: Int
    private var then: (() -> Void)?
    private var link: CADisplayLink?

    static func wait(_ frames: Int, then: @escaping () -> Void) {
        let wait = ScreenFrames(frames: frames, then: then)
        let link = CADisplayLink(target: wait, selector: #selector(frameShown))
        // Counted at 60 a second also where the screen goes faster, so that the wait is as long on
        // every device.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        wait.link = link
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { wait.finish() }
    }

    private init(frames: Int, then: @escaping () -> Void) {
        left = frames
        self.then = then
    }

    @objc private func frameShown() {
        left -= 1
        if left <= 0 { finish() }
    }

    private func finish() {
        link?.invalidate()
        link = nil
        let then = self.then
        self.then = nil
        then?()
    }
}
#endif
