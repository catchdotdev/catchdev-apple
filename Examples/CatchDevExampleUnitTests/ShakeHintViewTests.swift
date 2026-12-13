import UIKit
import XCTest
@testable import CatchDev

/// The "Shake to Report" hint on screen: how it looks with the config the dashboard set, where it
/// goes, what it leaves alone in the app's window, and that it is gone before the reporter takes
/// its screenshot. When it is due, and its config, are in the package's own tests
/// (`ShakeHintTests`); the whole of it, from launch, in `ShakeHintUITests`.
final class ShakeHintViewTests: XCTestCase {
    private var window: UIWindow?
    private let presenter = ShakeHintPresenter.shared
    /// Colours nothing else in these tests draws.
    private let styled = ShakeHintConfig(enabled: true, cornerRadius: 4, backgroundColor: "#FF00FF", textColor: "#00FF00")
    private let plain = ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: nil, textColor: nil)

    override func tearDown() {
        presenter.removeNow()
        presenter.reducesMotion = nil
        presenter.stay = 4
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// A screen of the app, in the key window.
    private func showHostScreen() -> UIViewController {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let host = UIViewController()
        host.view.backgroundColor = .white
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)
        return host
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func laidOut(_ config: ShakeHintConfig) -> ShakeHintView {
        let view = ShakeHintView(config: config)
        view.frame = CGRect(origin: .zero, size: view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        view.layoutIfNeeded()
        return view
    }

    private func rgb(_ color: UIColor?, _ style: UIUserInterfaceStyle = .light) -> [Int] {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color?.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())]
    }

    /// How many pixels of `image` are the styled hint's magenta.
    private func magentaPixels(in image: UIImage) throws -> Int {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for offset in stride(from: 0, to: bytes.count, by: 4)
        where bytes[offset] > 215 && bytes[offset + 1] < 40 && bytes[offset + 2] > 215 {
            count += 1
        }
        return count
    }

    // MARK: - The look

    func testTheConfigsRadiusAndColoursAreApplied() {
        let view = laidOut(styled)
        XCTAssertEqual(rgb(view.backgroundColor), [255, 0, 255], "the background the dashboard set")
        XCTAssertEqual(rgb(view.foregroundColor), [0, 255, 0], "the words, in the text colour")
        XCTAssertEqual(view.layer.cornerRadius, 4)
        XCTAssertEqual(view.bounds.height, 40)

        view.apply(ShakeHintConfig(enabled: true, cornerRadius: 0, backgroundColor: "#18181b", textColor: nil))
        view.layoutIfNeeded()
        XCTAssertEqual(rgb(view.backgroundColor), [24, 24, 27], "lower case is a colour too")
        XCTAssertEqual(view.layer.cornerRadius, 0, "square corners")
    }

    func testTheIconIsInTheColourOfTheWords() throws {
        func icon(of view: UIView) -> UIImageView? {
            for subview in view.subviews {
                if let image = subview as? UIImageView { return image }
                if let found = icon(of: subview) { return found }
            }
            return nil
        }
        let styledIcon = try XCTUnwrap(icon(of: laidOut(styled)), "the hint has an icon")
        XCTAssertNotNil(styledIcon.image, "the symbol exists on this iOS")
        XCTAssertEqual(rgb(styledIcon.tintColor), [0, 255, 0])
        let plainIcon = try XCTUnwrap(icon(of: laidOut(plain)))
        XCTAssertEqual(rgb(plainIcon.tintColor, .light), [250, 250, 250])
        XCTAssertEqual(rgb(plainIcon.tintColor, .dark), [24, 24, 27])
    }

    /// With no colour in the config, the hint is as the dashboard's preview draws it.
    func testWithoutColoursTheHintFollowsLightAndDark() {
        let view = laidOut(plain)
        XCTAssertEqual(rgb(view.backgroundColor, .light), [24, 24, 27], "#18181B in light mode")
        XCTAssertEqual(rgb(view.foregroundColor, .light), [250, 250, 250], "under #FAFAFA")
        XCTAssertEqual(rgb(view.backgroundColor, .dark), [250, 250, 250], "#FAFAFA in dark mode")
        XCTAssertEqual(rgb(view.foregroundColor, .dark), [24, 24, 27], "under #18181B")
        XCTAssertEqual(view.layer.cornerRadius, 14, "the default radius")

        // One colour set: the other stays the SDK's own.
        view.apply(ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: "#FF00FF", textColor: nil))
        XCTAssertEqual(rgb(view.backgroundColor, .dark), [255, 0, 255])
        XCTAssertEqual(rgb(view.foregroundColor, .dark), [24, 24, 27])
    }

    /// 40 points high, so no rounder than 20: past half the height the shape breaks.
    func testTheRadiusIsKeptToHalfTheHeight() {
        XCTAssertEqual(laidOut(ShakeHintConfig(enabled: true, cornerRadius: 24, backgroundColor: nil, textColor: nil)).layer.cornerRadius, 20)
        XCTAssertEqual(laidOut(ShakeHintConfig(enabled: true, cornerRadius: 20, backgroundColor: nil, textColor: nil)).layer.cornerRadius, 20)
        XCTAssertEqual(laidOut(ShakeHintConfig(enabled: true, cornerRadius: 19, backgroundColor: nil, textColor: nil)).layer.cornerRadius, 19)
    }

    func testTheHintIsOneButtonForVoiceOver() {
        let view = laidOut(plain)
        XCTAssertTrue(view.isAccessibilityElement, "one element, so its icon and label are not two more")
        XCTAssertEqual(view.accessibilityLabel, "Shake to Report")
        XCTAssertTrue(view.accessibilityTraits.contains(.button))
        XCTAssertEqual(view.accessibilityIdentifier, "catchdev.shakeHint")
        XCTAssertEqual(view.accessibilityIdentifier, CatchDevReporterAccessibility.shakeHint)
    }

    // MARK: - On screen

    func testTheHintSitsInTheBottomTrailingCornerInsideTheSafeArea() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true // no transform: its frame is where it rests
        presenter.show(plain, in: window) {}
        let hint = try XCTUnwrap(presenter.view)
        XCTAssertTrue(hint.superview === window, "in the app's own window")

        let safe = window.safeAreaLayoutGuide.layoutFrame
        XCTAssertEqual(hint.frame.maxX, safe.maxX - 16, accuracy: 0.5, "16 points from the trailing edge")
        XCTAssertEqual(hint.frame.maxY, safe.maxY - 16, accuracy: 0.5, "16 points above the bottom of the safe area")
        XCTAssertEqual(hint.frame.height, 40)
        XCTAssertGreaterThan(hint.frame.minX, safe.minX + 16, "a small pill, not a bar")
    }

    /// A tab bar is the app's. The hint rests above it, so that it covers none of its buttons.
    func testTheHintRestsAboveATabBar() throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        let tabs = UITabBarController()
        let page = UIViewController()
        page.view.backgroundColor = .white
        page.tabBarItem = UITabBarItem(title: "One", image: nil, tag: 0)
        tabs.viewControllers = [page]
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)
        let bar = tabs.tabBar.convert(tabs.tabBar.bounds, to: window)
        try XCTSkipIf(bar.minY < window.bounds.midY, "this device has its tab bar at the top")

        presenter.reducesMotion = true
        presenter.show(plain, in: window) {}
        let hint = try XCTUnwrap(presenter.view)
        XCTAssertLessThanOrEqual(hint.frame.maxY, bar.minY - 15.5, "16 points above the tab bar")
    }

    /// The hint takes the touches on itself and no others, and leaves the window as it was.
    func testTheHintLeavesTheAppsWindowAlone() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let field = UITextField(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        host.view.addSubview(field)
        field.becomeFirstResponder()
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).count

        presenter.reducesMotion = true
        presenter.show(plain, in: window) {}
        let hint = try XCTUnwrap(presenter.view)

        XCTAssertTrue(window.isKeyWindow, "the app's window is still the key window")
        XCTAssertTrue(field.isFirstResponder, "the keyboard's field keeps the keyboard")
        XCTAssertEqual(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).count, windows,
            "no window was added: nothing that could take the status bar or the rotation from the app"
        )
        XCTAssertTrue(window.rootViewController === host)

        let onHint = CGPoint(x: hint.frame.midX, y: hint.frame.midY)
        XCTAssertTrue(window.hitTest(onHint, with: nil) === hint, "a touch on the hint is the hint's")
        for point in [
            CGPoint(x: hint.frame.minX - 6, y: hint.frame.midY), CGPoint(x: hint.frame.midX, y: hint.frame.minY - 6),
            CGPoint(x: hint.frame.midX, y: hint.frame.maxY + 6), CGPoint(x: 40, y: 300), field.center,
        ] {
            let hit = window.hitTest(point, with: nil)
            XCTAssertNotNil(hit, "\(point) is the app's")
            XCTAssertFalse(hit === hint || hit?.isDescendant(of: hint) == true, "a touch at \(point) is not the hint's")
        }
        field.resignFirstResponder()
    }

    func testTheHintSlidesInAndWithReduceMotionFadesIn() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)

        presenter.reducesMotion = false
        presenter.show(plain, in: window) {}
        var hint = try XCTUnwrap(presenter.view)
        var keys = hint.layer.animationKeys() ?? []
        XCTAssertTrue(keys.contains { $0.contains("transform") }, "it slides: \(keys)")
        let from = try XCTUnwrap((hint.layer.animation(forKey: keys.first { $0.contains("transform") } ?? "") as? CABasicAnimation)?.fromValue as? NSValue)
        XCTAssertGreaterThanOrEqual(
            hint.frame.minX + from.caTransform3DValue.m41, window.bounds.maxX - 0.5, "from past the trailing edge"
        )
        XCTAssertFalse(keys.contains("opacity"), "and doesn't fade: \(keys)")

        presenter.reducesMotion = true
        presenter.show(plain, in: window) {}
        hint = try XCTUnwrap(presenter.view)
        keys = hint.layer.animationKeys() ?? []
        XCTAssertTrue(keys.contains("opacity"), "with Reduce Motion it fades: \(keys)")
        XCTAssertFalse(keys.contains { $0.contains("transform") }, "and doesn't move: \(keys)")
        XCTAssertTrue(hint.transform.isIdentity)
        func animated(_ view: UIView) -> Bool {
            !(view.layer.animationKeys() ?? []).isEmpty || view.subviews.contains(where: animated)
        }
        XCTAssertFalse(hint.subviews.contains(where: animated), "and its icon keeps still")
    }

    func testTheHintLeavesByItselfAndASecondOneReplacesTheFirst() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.stay = 0.3
        presenter.show(plain, in: window) {}
        let first = try XCTUnwrap(presenter.view)
        presenter.show(styled, in: window) {}
        let second = try XCTUnwrap(presenter.view)
        XCTAssertNil(first.superview, "never two hints")
        XCTAssertTrue(presenter.isShowing)

        spin(until: { !presenter.isShowing }, timeout: 5)
        XCTAssertFalse(presenter.isShowing, "it leaves by itself")
        XCTAssertNil(second.superview)
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView }, "nothing of it stays in the app's window")
    }

    /// The timer of a hint that is gone takes no later hint off.
    func testAHintThatWasTakenOffTakesNoLaterOneWithIt() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.stay = 0.2
        presenter.show(plain, in: window) {}
        presenter.removeNow()
        presenter.stay = 30
        presenter.show(plain, in: window) {}
        spin(until: { !presenter.isShowing }, timeout: 1.5)
        XCTAssertTrue(presenter.isShowing, "the second hint has its own time")
    }

    func testATapTakesTheHintOffAndTellsWhoeverShowedIt() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        var taps = 0
        presenter.show(plain, in: window) { taps += 1 }
        let hint = try XCTUnwrap(presenter.view)

        hint.sendActions(for: .touchUpInside)

        XCTAssertEqual(taps, 1)
        XCTAssertNil(hint.superview, "gone at once")
        XCTAssertFalse(presenter.isShowing)
    }

    // MARK: - Never in a screenshot

    /// The hint is in the window a screenshot is taken of. This is what the next test is about.
    func testAScreenshotTakenWhileTheHintIsUpShowsIt() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.show(styled, in: window) {}
        spin(until: { false }, timeout: 0.6) // faded in
        let withHint = try XCTUnwrap(ScreenshotCapturer.capture())
        XCTAssertGreaterThan(try magentaPixels(in: withHint), 500, "precondition: the hint is in a screenshot of the window")

        presenter.removeNow()
        var after: UIImage?
        ScreenshotCapturer.captureOnceShown { after = $0 }
        spin(until: { after != nil })
        XCTAssertEqual(try magentaPixels(in: try XCTUnwrap(after)), 0, "taken off, it is in none")
    }

    /// `presentReporter()` (and a shake, which calls it) takes the hint off before it captures the
    /// screen: the screenshot the reporter opens with has no hint in it.
    func testTheReporterTakesTheHintOffBeforeItsScreenshot() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.show(styled, in: window) {}
        spin(until: { false }, timeout: 0.6)
        XCTAssertGreaterThan(try magentaPixels(in: try XCTUnwrap(ScreenshotCapturer.capture())), 500, "precondition")

        CatchDev.presentReporter()
        spin(until: { (host.presentedViewController as? ReporterContainer)?.reporter?.isViewLoaded == true })

        XCTAssertFalse(presenter.isShowing, "the hint is gone")
        let container = try XCTUnwrap(host.presentedViewController as? ReporterContainer, "the reporter did not open")
        let screenshot = try XCTUnwrap(container.reporter?.originalScreenshot, "the reporter has no screenshot")
        XCTAssertEqual(try magentaPixels(in: screenshot), 0, "the reporter's screenshot has no hint in it")
        spin(until: { !container.isBeingPresented })
    }

    func testAShakeTakesTheHintOffToo() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.show(styled, in: window) {}

        window.motionEnded(.motionShake, with: nil)
        spin(until: { (host.presentedViewController as? ReporterContainer)?.reporter?.isViewLoaded == true })

        XCTAssertFalse(presenter.isShowing)
        let container = try XCTUnwrap(host.presentedViewController as? ReporterContainer, "the shake did not open the reporter")
        XCTAssertEqual(try magentaPixels(in: try XCTUnwrap(container.reporter?.originalScreenshot)), 0)
        spin(until: { !container.isBeingPresented })
    }

    /// An app that turns the hint off, or shake-to-report with it, has no hint from then on: one
    /// that is up goes.
    func testTurningTheHintOrShakeToReportOffTakesAHintOff() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        addTeardownBlock {
            CatchDev.isShakeHintEnabled = true
            CatchDev.isShakeToReportEnabled = true
        }

        presenter.show(plain, in: window) {}
        CatchDev.isShakeHintEnabled = false
        XCTAssertFalse(presenter.isShowing, "isShakeHintEnabled = false")
        CatchDev.isShakeHintEnabled = true

        presenter.show(plain, in: window) {}
        CatchDev.isShakeToReportEnabled = false
        XCTAssertFalse(presenter.isShowing, "isShakeToReportEnabled = false: there is nothing to hint at")
    }
}
