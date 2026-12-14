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

    /// How many frames of the screen pass before the reporter takes its screenshot, at the least
    /// (``captureOnceShown(_:)``). The screen showed a change after one, in every test; the second
    /// is for a frame that comes late.
    static let framesBeforeCapture = 2

    /// How long the masked views stay where they are before the reporter takes its screenshot, once
    /// one of them has moved since the reporter was asked for. It is also how far back the block of a
    /// view covers where the view was. The screen can show a view that moves where it was a few frames
    /// before: on iOS 15.5 in CI (Dec 11, 2026), a strip of a view on a sheet on its way up showed
    /// about 100 points past where its layers said it was. A quarter of a second is 15 frames.
    static let stillFor: CFTimeInterval = 0.25

    /// How long the reporter waits at most, from when it is asked for, for the masked views to stop.
    static let waitAtMost: CFTimeInterval = 1

    /// The screenshot the reporter attaches. `done` gets it on the main thread, or `nil` as from
    /// ``capture(seen:)``. Main thread.
    ///
    /// The app can change a masked view in the turn of the run loop that opens the reporter, or
    /// just before it: hide it, remove it, move it. The screen shows the change a frame later, and
    /// a screenshot taken meanwhile shows the view whole, where its block no longer is. So the
    /// screenshot is taken ``framesBeforeCapture`` frames of the screen from now, at the earliest.
    ///
    /// While a view moves, the screen can show it some frames behind where its layers say, and a block
    /// where the layers put it leaves a strip of the view in the screenshot. So where the masked views
    /// are is looked at in every frame of the screen (``MaskWatch``). Once one of them has moved, the
    /// screenshot waits until they have all stayed where they are for ``stillFor``, and
    /// ``waitAtMost`` at most. The block of each view covers wherever it was in the last ``stillFor``:
    /// where it stopped, or, for a view still moving after ``waitAtMost``, its way in that time.
    ///
    /// The **Shake to Report** hint is the SDK's own, and never in a screenshot. Whoever put one
    /// in the window, it is taken out in every frame until the screenshot, which is taken
    /// ``framesBeforeCapture`` frames after the last one was taken out, at the earliest.
    static func captureOnceShown(_ done: @escaping (UIImage?) -> Void) {
        MaskWatch.start { seen in done(capture(seen: seen)) }
    }

    /// The screen, or `nil` when it couldn't be captured: there is no window to draw, or
    /// `drawHierarchy` says the snapshot is missing part of it. An incomplete snapshot is blank,
    /// or worse, so it is not a screenshot: the reporter says so instead of attaching it. `seen` is
    /// where each masked view was before, in the points of the window (``MaskWatch``), and its block
    /// covers that as well.
    static func capture(seen: [ObjectIdentifier: CGRect] = [:]) -> UIImage? {
        guard let window = window() else { return nil }
        var drawn = false
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { context in
            // What moves on the screen goes on moving while the window is drawn, so where the masked views
            // are is looked up both before and after (`ScreenshotMask.blocks`).
            let before = ScreenshotMask.places(in: window)
            let start = CACurrentMediaTime()
            drawn = !failsForTesting && window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            let elapsed = CACurrentMediaTime() - start
            if drawn {
                let blocks = ScreenshotMask.blocks(in: window, before: before, elapsed: elapsed, seen: seen)
                ScreenshotMask.paint(blocks, on: context.cgContext)
            }
        }
        return drawn ? image : nil
    }

    /// The window the screenshot is of: the key window, in a scene in front, as the hint chooses
    /// it (``ShakeHintPresenter/hostWindow(among:)``), so that the hint is taken out of the window
    /// that is captured. Without one (the app is not active), the first scene's key window or
    /// first window.
    static func window() -> UIWindow? {
        window(among: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map {
            (isActive: $0.activationState == .foregroundActive, windows: $0.windows)
        })
    }

    static func window(among scenes: [(isActive: Bool, windows: [UIWindow])]) -> UIWindow? {
        if let window = ShakeHintPresenter.hostWindow(among: scenes) { return window }
        let windows = (scenes.first { $0.isActive } ?? scenes.first)?.windows ?? []
        return windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }
}

/// Where the masked views are in each frame of the screen, from when the reporter is asked for until
/// its screenshot is taken (``ScreenshotCapturer/captureOnceShown(_:)``). Frames are counted by a
/// display link at 60 a second, and the screenshot is taken in the first frame a second after the
/// reporter was asked for, at the latest. In the background, where the screen shows none, it is taken
/// after a fifth of a second.
private final class MaskWatch: NSObject {
    /// Where each masked view was in one frame of the screen: where its frame puts it and where the
    /// screen shows it, together, in the points of the window the screenshot was to be of.
    private struct Look {
        let time: CFTimeInterval
        let window: ObjectIdentifier
        let places: [ObjectIdentifier: CGRect]
    }

    private let started = CACurrentMediaTime()
    private var looks: [Look] = []
    private var frames = 0
    /// The frame in which a hint was last taken out of the window.
    private var hintTakenOutIn = 0
    /// When a masked view was last seen somewhere it wasn't in the frame before (moved, resized,
    /// shown, hidden or gone), or away from where its frame puts it with an animation that can
    /// still move it (``ScreenshotMask/motion(of:)``).
    private var lastMoved: CFTimeInterval?
    /// The animations that had ended and were kept, by their own times, in the frame before.
    private var lastKept: Set<ScreenshotMask.KeptAnimation> = []
    private var then: (([ObjectIdentifier: CGRect]) -> Void)?
    private var link: CADisplayLink?

    static func start(then: @escaping ([ObjectIdentifier: CGRect]) -> Void) {
        let watch = MaskWatch(then: then)
        let link = CADisplayLink(target: watch, selector: #selector(frameShown))
        // Counted at 60 a second also where the screen goes faster, so that the wait is as long on
        // every device.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        watch.link = link
        // In front, the display link decides, however late its first frame comes. The work that keeps the
        // main thread busy as the reporter is asked for, such as laying out a screen that is pushed, often
        // starts a view moving, and the screen shows it only once that work is done.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if !MaskWatch.screenShowsFrames() { watch.finish() }
        }
        // For when the screen stops showing frames meanwhile: the app goes to the background.
        DispatchQueue.main.asyncAfter(deadline: .now() + ScreenshotCapturer.waitAtMost) { watch.finish() }
    }

    /// Whether the screen shows frames of the window the screenshot is of: its scene is in front.
    private static func screenShowsFrames() -> Bool {
        switch ScreenshotCapturer.window()?.windowScene?.activationState {
        case .foregroundActive?, .foregroundInactive?: return true
        default: return false
        }
    }

    private init(then: @escaping ([ObjectIdentifier: CGRect]) -> Void) {
        self.then = then
    }

    @objc private func frameShown() {
        frames += 1
        if let window = ScreenshotCapturer.window(), ShakeHintView.takeOut(of: window) { hintTakenOutIn = frames }
        // The screen shows the window without it some frames later, whatever else is waited for.
        look()
        guard frames - hintTakenOutIn >= ScreenshotCapturer.framesBeforeCapture else { return }
        let now = CACurrentMediaTime()
        if now - started < ScreenshotCapturer.waitAtMost {
            guard frames >= ScreenshotCapturer.framesBeforeCapture else { return }
            if let lastMoved, now - lastMoved < ScreenshotCapturer.stillFor { return }
        }
        finish()
    }

    private func look() {
        guard let window = ScreenshotCapturer.window() else { return }
        let found = ScreenshotMask.places(in: window, flush: false)
        let places = found.compactMapValues { place -> CGRect? in
            let area = place.laidOut.union(place.shown)
            return area.isNull ? nil : area
        }
        let look = Look(time: CACurrentMediaTime(), window: ObjectIdentifier(window), places: places)
        if let last = looks.last, moved(from: last, to: look) { lastMoved = look.time }
        // A view that the screen shows somewhere else than its frame puts it is on its way there
        // while an animation is to begin or is running, also in the frames in which it doesn't
        // move: an animation with a delay, or one that the system has not begun yet. On a loaded
        // machine that took more frames than are waited for (iOS 15.5 in CI, Dec 12 and 13, 2026),
        // and the screenshot was of the view at its start.
        var kept: Set<ScreenshotMask.KeptAnimation> = []
        var onItsWay = false
        for place in found.values where Self.isAway(place) {
            switch place.motion {
            case .atRest: break
            case .onItsWay: onItsWay = true
            case .atRestIfBegun(let animations):
                // Believed once they read the same in two frames. Nothing is taken in the first.
                if !looks.isEmpty, !animations.isSubset(of: lastKept) { onItsWay = true }
                kept.formUnion(animations)
            }
        }
        lastKept = kept
        if onItsWay { lastMoved = look.time }
        looks.append(look)
    }

    /// Whether the screen shows a masked view somewhere else than its frame puts it, or shows one
    /// that its frame hides, or doesn't show one that its frame has.
    private static func isAway(_ place: ScreenshotMask.Place) -> Bool {
        let (to, at) = (place.laidOut, place.shown)
        guard !to.isNull, !at.isNull else { return to.isNull != at.isNull }
        return abs(to.minX - at.minX) > 0.1 || abs(to.maxX - at.maxX) > 0.1
            || abs(to.minY - at.minY) > 0.1 || abs(to.maxY - at.maxY) > 0.1
    }

    private func moved(from last: Look, to look: Look) -> Bool {
        guard last.window == look.window, last.places.count == look.places.count else { return true }
        return look.places.contains { view, area in
            guard let before = last.places[view] else { return true }
            return abs(area.minX - before.minX) > 0.01 || abs(area.maxX - before.maxX) > 0.01
                || abs(area.minY - before.minY) > 0.01 || abs(area.maxY - before.maxY) > 0.01
        }
    }

    private func finish() {
        guard let then else { return }
        self.then = nil
        link?.invalidate()
        link = nil
        then(seen())
    }

    /// Where each masked view was in the last ``ScreenshotCapturer/stillFor``, in the window the
    /// screenshot is of. The last look before that time counts too: the views were on their way from
    /// there to the next one.
    private func seen() -> [ObjectIdentifier: CGRect] {
        guard let window = ScreenshotCapturer.window() else { return [:] }
        let since = CACurrentMediaTime() - ScreenshotCapturer.stillFor
        let first = looks.lastIndex { $0.time <= since } ?? 0
        var seen: [ObjectIdentifier: CGRect] = [:]
        for look in looks[first...] where look.window == ObjectIdentifier(window) {
            for (view, area) in look.places { seen[view] = (seen[view] ?? .null).union(area) }
        }
        return seen
    }
}
#endif
