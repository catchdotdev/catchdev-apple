import UIKit
import XCTest
@testable import CatchDev

/// The "Shake to Report" hint on screen: how it looks and moves, where it
/// goes, what it leaves alone in the app's window, and that it is gone before the reporter takes
/// its screenshot. When it is due, and its config, are in the package's own tests
/// (`ShakeHintTests`); the whole of it, from launch, in `ShakeHintUITests`.
final class ShakeHintViewTests: XCTestCase {
    private var window: UIWindow?
    private let presenter = ShakeHintPresenter.shared
    /// Colours nothing else in these tests draws.
    private let styled = ShakeHintConfig(enabled: true, cornerRadius: 4, backgroundColor: "#FF00FF", textColor: "#00FF00")
    private let plain = ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: nil, textColor: nil)
    private let appIsActive = ShakeHintPresenter.shared.appIsActive

    override func tearDown() {
        // A test that said a keyboard is up says it is gone.
        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        presenter.removeNow()
        presenter.reducesMotion = nil
        presenter.stay = ShakeHintMotion.designedHold
        presenter.seenAfter = 1
        presenter.appIsActive = appIsActive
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
    @discardableResult
    private func showHostScreen(_ host: UIViewController = UIViewController()) -> UIViewController {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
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

    /// A hint in a window of the given style: a view in no window is told no style on every
    /// iOS (a detached view's override was not seen on CI's simulators).
    private func laidOut(_ style: UIUserInterfaceStyle = .light) -> ShakeHintView {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        window.overrideUserInterfaceStyle = style
        window.isHidden = false
        addTeardownBlock { window.isHidden = true }
        let view = ShakeHintView()
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = CGRect(origin: .zero, size: ShakeHintView.size)
        window.addSubview(view)
        view.layoutIfNeeded()
        return view
    }

    private func rgb(_ color: UIColor?, _ style: UIUserInterfaceStyle = .light) -> [Int] {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color?.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())]
    }

    /// The pixels of `image`, as sRGB bytes, and its width and height.
    private func pixels(of image: UIImage) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (bytes, width, height)
    }

    /// How many pixels of `image`, a screenshot of a white screen, are the hint's: its pill
    /// (near black in a light app) or its phone's screen (purple to pink).
    private func hintPixels(in image: UIImage) throws -> Int {
        let (bytes, _, _) = try pixels(of: image)
        var count = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let r = Int(bytes[offset]), g = Int(bytes[offset + 1]), b = Int(bytes[offset + 2])
            if (r < 24 && g < 24 && b < 24) || (r > g + 60 && b > g + 60) { count += 1 }
        }
        return count
    }

    /// The hint, at rest, drawn on a white screen with the room its phone takes around it.
    private func drawn(_ style: UIUserInterfaceStyle) throws -> (image: UIImage, pill: CGRect) {
        let host = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        window.overrideUserInterfaceStyle = style
        host.view.backgroundColor = style == .dark ? .black : .white
        window.rootViewController = host
        window.isHidden = false
        addTeardownBlock { window.isHidden = true }
        let hint = ShakeHintView()
        hint.translatesAutoresizingMaskIntoConstraints = true
        hint.frame = CGRect(origin: CGPoint(x: 60, y: 40), size: ShakeHintView.size)
        host.view.addSubview(hint)
        window.layoutIfNeeded()
        hint.apply(ShakeHintMotion.rest)
        // The layers themselves, drawn now: a window in no scene is not on a screen, and
        // drawHierarchy gives black for it.
        func display(_ view: UIView) {
            view.layer.displayIfNeeded()
            view.subviews.forEach(display)
        }
        display(window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.layer.render(in: context.cgContext)
        }
        return (image, hint.frame)
    }

    // MARK: - The look

    /// A pill of 92 by 36, fully rounded, in the design's colours for light and dark apps.
    func testTheHintIsAPillInTheDesignsColours() {
        let light = laidOut(.light)
        XCTAssertEqual(light.bounds.size, CGSize(width: 92, height: 36))
        XCTAssertEqual(ShakeHintView.size, CGSize(width: 92, height: 36))
        XCTAssertEqual(rgb(light.pillColor), [9, 9, 11], "#09090B in a light app")
        XCTAssertEqual(light.palette, .light)
        XCTAssertEqual(ShakeHintView.Palette.light.words, "#FAFAFA")
        XCTAssertEqual(ShakeHintView.Palette.light.dimWords, "#A1A1AA")

        let dark = laidOut(.dark)
        XCTAssertEqual(rgb(dark.pillColor), [250, 250, 250], "#FAFAFA in a dark app")
        XCTAssertEqual(dark.palette, .dark)
        XCTAssertEqual(ShakeHintView.Palette.dark.words, "#09090B")
        XCTAssertEqual(ShakeHintView.Palette.dark.dimWords, "#6B6B74")
    }

    /// "Report" goes from the dim colour to the bright one with the pose's brightness.
    func testReportIsDimThenBright() {
        XCTAssertEqual(rgb(ShakeHintCanvas.reportColor(.light, brightness: 0)), [161, 161, 170])
        XCTAssertEqual(rgb(ShakeHintCanvas.reportColor(.light, brightness: 1)), [250, 250, 250])
        XCTAssertEqual(rgb(ShakeHintCanvas.reportColor(.dark, brightness: 0)), [107, 107, 116])
        XCTAssertEqual(rgb(ShakeHintCanvas.reportColor(.dark, brightness: 1)), [9, 9, 11])
    }

    /// What is drawn: the pill's colour at its right end, the phone's screen (its purple and
    /// pink) on its left, and the phone reaching above and below the pill, unclipped.
    func testThePhoneIsDrawnOnThePillAndSticksOutOfIt() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let (image, pill) = try drawn(style)
            let (bytes, width, _) = try pixels(of: image)
            let scale = image.scale
            func at(_ x: CGFloat, _ y: CGFloat) -> [Int] {
                let offset = (Int(y * scale) * width + Int(x * scale)) * 4
                return [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])]
            }
            let fill = style == .dark ? [250, 250, 250] : [9, 9, 11]
            let end = at(pill.maxX - 10, pill.midY)
            XCTAssertTrue(zip(end, fill).allSatisfy { abs($0 - $1) <= 3 }, "\(style.rawValue): the pill's colour, \(end)")

            // The phone's screen: much more red and blue than green.
            func screen(_ rect: CGRect) -> Int {
                var count = 0
                for y in stride(from: rect.minY, to: rect.maxY, by: 0.5) {
                    for x in stride(from: rect.minX, to: rect.maxX, by: 0.5) {
                        let p = at(x, y)
                        if p[0] > p[1] + 60, p[2] > p[1] + 60 { count += 1 }
                    }
                }
                return count
            }
            XCTAssertGreaterThan(screen(CGRect(x: pill.minX, y: pill.minY, width: 39, height: pill.height)), 100, "the phone is on the pill")
            XCTAssertGreaterThan(screen(CGRect(x: pill.minX, y: pill.minY - 8, width: 39, height: 8)), 4, "it reaches above the pill")
            XCTAssertEqual(screen(CGRect(x: pill.minX + 40, y: pill.minY, width: 50, height: pill.height)), 0, "and not into the words")

            // The words: drawn in the bright colour, right of the phone.
            let words = style == .dark ? [9, 9, 11] : [250, 250, 250]
            var lit = 0
            for y in stride(from: pill.minY + 4, to: pill.midY, by: 0.5) {
                for x in stride(from: pill.minX + 39, to: pill.minX + 80, by: 0.5) {
                    if zip(at(x, y), words).allSatisfy({ abs($0 - $1) <= 30 }) { lit += 1 }
                }
            }
            XCTAssertGreaterThan(lit, 20, "\(style.rawValue): \"Shake\" is drawn")
        }
    }

    /// A notice: one element that VoiceOver reads as text, and no button.
    func testTheHintIsTextForVoiceOverAndNoButton() {
        let view = laidOut()
        XCTAssertTrue(view.isAccessibilityElement, "one element, so its phone and words are not two more")
        XCTAssertEqual(view.accessibilityLabel, "Shake to report")
        XCTAssertTrue(view.accessibilityTraits.contains(.staticText))
        XCTAssertFalse(view.accessibilityTraits.contains(.button), "nothing to press")
        XCTAssertFalse((view as UIView) is UIControl)
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertEqual(view.accessibilityIdentifier, "catchdev.shakeHint")
        XCTAssertEqual(view.accessibilityIdentifier, CatchDevReporterAccessibility.shakeHint)
    }

    /// The look the dashboard used to set (colours, a radius) is still sent to older SDKs. This
    /// one draws the design whatever it says.
    func testTheConfigsOldLookIsNotUsed() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        window.overrideUserInterfaceStyle = .light
        presenter.reducesMotion = true
        XCTAssertTrue(presenter.show(styled, in: window))
        let hint = try XCTUnwrap(presenter.view)
        hint.layoutIfNeeded()
        XCTAssertEqual(rgb(hint.pillColor), [9, 9, 11], "not the magenta of the config")
        XCTAssertEqual(hint.layer.sublayers?.compactMap { $0.cornerRadius }.max(), 18, "fully rounded, not 4")
    }

    // MARK: - On screen

    func testTheHintSitsInTheBottomTrailingCornerInsideTheSafeArea() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true // no transform: its frame is where it rests
        presenter.show(plain, in: window)
        let hint = try XCTUnwrap(presenter.view)
        XCTAssertTrue(hint.superview === window, "in the app's own window")

        let safe = window.safeAreaLayoutGuide.layoutFrame
        XCTAssertEqual(hint.frame.maxX, safe.maxX - 16, accuracy: 0.5, "16 points from the trailing edge")
        XCTAssertEqual(hint.frame.maxY, safe.maxY - 12, accuracy: 0.5, "12 points above the bottom of the safe area")
        XCTAssertEqual(hint.frame.size, CGSize(width: 92, height: 36), "a small pill, not a bar")
    }

    /// In a language read from right to left, the bottom trailing corner is the bottom left.
    func testRightToLeftTheHintSitsInTheBottomLeftCorner() throws {
        let host = UIViewController()
        _ = showHostScreen(host)
        let window = try XCTUnwrap(self.window)
        window.semanticContentAttribute = .forceRightToLeft
        host.view.semanticContentAttribute = .forceRightToLeft
        XCTAssertEqual(window.effectiveUserInterfaceLayoutDirection, .rightToLeft, "precondition")
        presenter.reducesMotion = true
        XCTAssertTrue(presenter.show(plain, in: window))
        let hint = try XCTUnwrap(presenter.view)
        let safe = window.safeAreaLayoutGuide.layoutFrame
        XCTAssertEqual(hint.frame.minX, safe.minX + 16, accuracy: 0.5, "16 points from the left edge")
        XCTAssertEqual(hint.frame.maxY, safe.maxY - 12, accuracy: 0.5)
    }

    /// A tab bar is the app's. The hint rests above it, so that it covers none of its buttons.
    func testTheHintRestsAboveATabBar() throws {
        let tabs = UITabBarController()
        tabs.viewControllers = (0..<3).map { index in
            let page = UIViewController()
            page.view.backgroundColor = .white
            page.tabBarItem = UITabBarItem(title: "Tab \(index)", image: UIImage(systemName: "star"), tag: index)
            return page
        }
        showHostScreen(tabs)
        let window = try XCTUnwrap(self.window)
        spin(until: { false }, timeout: 0.3)
        // An iPad has its tabs at the top, and keeps the old bar, hidden, with a frame at the
        // bottom: only a bar that can be seen there is one to keep clear of.
        let bar = tabs.tabBar.convert(tabs.tabBar.bounds, to: window)
        var seen = tabs.tabBar.window != nil
        var view: UIView? = tabs.tabBar
        while let current = view {
            if current.isHidden || current.alpha < 0.01 { seen = false }
            view = current.superview
        }
        try XCTSkipUnless(seen && bar.minY > window.bounds.midY, "this device has no tab bar at the bottom")

        presenter.reducesMotion = true
        presenter.show(plain, in: window)
        let hint = try XCTUnwrap(presenter.view)
        XCTAssertEqual(hint.frame.maxY, bar.minY - 12, accuracy: 0.5, "12 points above the tab bar")
    }

    /// The space under the hint is measured again when the window is laid out anew (the device
    /// turned), not once as the hint comes.
    func testTheHintKeepsClearOfWhatIsAtTheBottomAfterTheWindowIsLaidOutAnew() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.stay = 30
        presenter.show(plain, in: window)
        let hint = try XCTUnwrap(presenter.view)
        let before = hint.frame

        // The screen grows a bar at its bottom, and the window gets another size.
        host.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: 60, right: 0)
        let size = window.frame.size
        addTeardownBlock { window.frame.size = size }
        window.frame.size.height -= 100
        spin(until: { hint.frame.maxY < before.maxY - 150 }, timeout: 3)

        let safe = host.view.convert(host.view.safeAreaLayoutGuide.layoutFrame, to: window)
        XCTAssertEqual(hint.frame.maxY, safe.maxY - 12, accuracy: 0.5, "12 points above the screen's own bar, in the window as it is now")
    }

    /// The hint takes no touches, not even on itself, and leaves the window as it was.
    func testTheHintLeavesTheAppsWindowAlone() throws {
        final class Responder: UIView {
            override var canBecomeFirstResponder: Bool { true }
        }
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let responder = Responder(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        host.view.addSubview(responder)
        XCTAssertTrue(responder.becomeFirstResponder())
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).count
        let subviews = window.subviews.count

        presenter.reducesMotion = true
        presenter.show(plain, in: window)
        let hint = try XCTUnwrap(presenter.view)
        spin(until: { false }, timeout: 0.6) // faded in

        XCTAssertTrue(window.isKeyWindow, "the app's window is still the key window")
        XCTAssertTrue(responder.isFirstResponder, "the first responder is still the app's")
        XCTAssertEqual(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).count, windows,
            "no window was added: nothing that could take the status bar or the rotation from the app"
        )
        XCTAssertTrue(window.rootViewController === host)

        for point in [
            CGPoint(x: hint.frame.midX, y: hint.frame.midY), CGPoint(x: hint.frame.minX + 4, y: hint.frame.minY + 4),
            CGPoint(x: hint.frame.minX - 6, y: hint.frame.midY), CGPoint(x: hint.frame.midX, y: hint.frame.minY - 6),
            CGPoint(x: hint.frame.midX, y: hint.frame.maxY + 6), CGPoint(x: 40, y: 300), responder.center,
        ] {
            let hit = window.hitTest(point, with: nil)
            XCTAssertNotNil(hit, "\(point) is the app's")
            XCTAssertFalse(hit === hint || hit?.isDescendant(of: hint) == true, "a touch at \(point) is not the hint's")
        }

        presenter.removeNow()
        XCTAssertEqual(window.subviews.count, subviews, "taken off, nothing of the SDK's is left in the window")
        responder.resignFirstResponder()
    }

    /// It starts past the trailing edge and slides in to rest; with Reduce Motion it stays in its
    /// place, at rest, and fades in.
    func testTheHintSlidesInAndWithReduceMotionFadesIn() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)

        presenter.reducesMotion = false
        presenter.show(plain, in: window)
        var hint = try XCTUnwrap(presenter.view)
        XCTAssertTrue(hint.isPlaying)
        XCTAssertGreaterThanOrEqual(hint.frame.minX, window.bounds.maxX - 0.5, "from past the trailing edge: \(hint.frame)")
        XCTAssertEqual(hint.alpha, 1, "and doesn't fade")
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 0.2)
        XCTAssertEqual(hint.transform.tx, 0, accuracy: 0.01, "in its place")
        XCTAssertEqual(hint.pose.sheetOffset, 22, accuracy: 0.01, "the report sheet not yet up")
        spin(until: { false }, timeout: 1)
        XCTAssertEqual(hint.pose.sheetOffset, 0, accuracy: 0.01, "the report sheet up on the phone")
        XCTAssertEqual(hint.pose.angle, -13, accuracy: 0.01, "the phone at rest")

        presenter.reducesMotion = true
        presenter.show(plain, in: window)
        hint = try XCTUnwrap(presenter.view)
        XCTAssertEqual(hint.alpha, 0, accuracy: 0.01, "with Reduce Motion it fades in")
        XCTAssertTrue(hint.transform.isIdentity, "and doesn't move")
        spin(until: { false }, timeout: 0.2)
        XCTAssertTrue(hint.alpha > 0.1 && hint.alpha < 0.99, "fading in: \(hint.alpha)")
        XCTAssertTrue(hint.transform.isIdentity)
        XCTAssertEqual(hint.pose, ShakeHintMotion.Pose(offset: 0, angle: -13, wordOffset: 0, sheetOffset: 0, reportBrightness: 0, opacity: hint.pose.opacity), "at rest")
    }

    /// As designed, it is gone 4.7 seconds after it starts to come.
    func testTheHintIsGoneAfter4Point7Seconds() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = false
        XCTAssertEqual(presenter.stay, 3.26)
        let start = Date()
        presenter.show(plain, in: window)
        spin(until: { !presenter.isShowing }, timeout: 8)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(Date().timeIntervalSince(start), 4.7, accuracy: 0.4)
    }

    func testTheHintLeavesByItselfAndASecondOneReplacesTheFirst() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.stay = 0.3
        presenter.show(plain, in: window)
        let first = try XCTUnwrap(presenter.view)
        presenter.show(styled, in: window)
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
        presenter.show(plain, in: window)
        presenter.removeNow()
        presenter.stay = 30
        presenter.show(plain, in: window)
        spin(until: { !presenter.isShowing }, timeout: 1.5)
        XCTAssertTrue(presenter.isShowing, "the second hint has its own time")
    }

    // MARK: - Where and when it does not come

    /// The hint is the topmost view of the window, so over an alert or a sheet it would sit
    /// bright on the dimmed screen and take a tap meant for what is under it.
    func testNoHintComesOverAnAlertOrASheet() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true

        let alert = UIAlertController(title: "Delete this café?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive))
        host.present(alert, animated: false)
        spin(until: { alert.view.window != nil && !alert.isBeingPresented })
        XCTAssertFalse(presenter.show(plain, in: window), "over an alert")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })
        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })

        let sheet = UIViewController()
        sheet.view.backgroundColor = .white
        sheet.modalPresentationStyle = .pageSheet
        host.present(sheet, animated: false)
        spin(until: { sheet.view.window != nil && !sheet.isBeingPresented })
        XCTAssertFalse(presenter.show(plain, in: window), "over a sheet")
        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })

        // A screen that fills the window is a screen like any other.
        let screen = UIViewController()
        screen.view.backgroundColor = .white
        screen.modalPresentationStyle = .fullScreen
        host.present(screen, animated: false)
        spin(until: { screen.view.window != nil && !screen.isBeingPresented })
        XCTAssertTrue(presenter.show(plain, in: window), "over a screen presented full screen")
        let hint = try XCTUnwrap(presenter.view)
        XCTAssertTrue(window.subviews.last === hint, "on top of it")
        presenter.removeNow()

        host.dismiss(animated: false)
        spin(until: { host.presentedViewController == nil })
        XCTAssertTrue(presenter.show(plain, in: window), "and with nothing up")
    }

    /// Under a keyboard nobody sees it. One that is up when a keyboard comes goes.
    func testNoHintComesWhileAKeyboardIsUpAndOneThatIsUpGoes() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        XCTAssertTrue(presenter.show(plain, in: window))

        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        XCTAssertFalse(presenter.isShowing, "the keyboard comes up: the hint goes")
        XCTAssertFalse(presenter.show(plain, in: window), "and none comes while it is up")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })

        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        XCTAssertTrue(presenter.show(plain, in: window), "the keyboard is gone")
    }

    /// An app can start the SDK with its keyboard already up: no notification says so then.
    /// Until a keyboard has come or gone, text that is being edited counts as a keyboard.
    func testNoHintComesWhileTextIsEditedBeforeAnyKeyboardWasSeen() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        // A presenter that has heard of no keyboard: its own notification centre.
        let center = NotificationCenter()
        let presenter = ShakeHintPresenter(notifications: center)
        addTeardownBlock { presenter.removeNow() }
        let field = UITextField(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        host.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        addTeardownBlock { field.resignFirstResponder() }

        XCTAssertFalse(presenter.show(plain, in: window), "text is being edited")
        XCTAssertFalse(presenter.isShowing)

        // Once a keyboard was seen to go, what is known counts, not the guess.
        center.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        XCTAssertTrue(presenter.show(plain, in: window), "the keyboard went, the field is still edited (a hardware keyboard)")
        presenter.removeNow()

        let fresh = ShakeHintPresenter(notifications: NotificationCenter())
        addTeardownBlock { fresh.removeNow() }
        field.resignFirstResponder()
        XCTAssertTrue(fresh.show(plain, in: window), "nothing is being edited")
    }

    /// A chat screen: the screen itself is first responder and docks its composer bar as its
    /// `inputAccessoryView`. The bar is at the bottom of the screen with no keyboard, and UIKit
    /// posts no keyboard notification for it.
    func testNoHintComesWhileABarIsDockedInAKeyboardsPlace() throws {
        final class Chat: UIViewController {
            let bar = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 96))
            override var canBecomeFirstResponder: Bool { true }
            override var inputAccessoryView: UIView? { bar }
        }
        let navigation = UINavigationController(rootViewController: UIViewController())
        showHostScreen(navigation)
        let window = try XCTUnwrap(self.window)
        // One presenter that has heard of no keyboard, and one that heard the last one go.
        let unknowing = ShakeHintPresenter(notifications: NotificationCenter())
        let centre = NotificationCenter()
        let knowing = ShakeHintPresenter(notifications: centre)
        centre.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        addTeardownBlock { unknowing.removeNow(); knowing.removeNow() }
        knowing.reducesMotion = true
        knowing.seenAfter = 20
        knowing.stay = 30

        // A hint is up as the chat screen comes with its bar: the window is laid out, and the
        // hint goes then, long before it would be counted as seen.
        var seen = 0
        XCTAssertTrue(knowing.show(plain, in: window, onSeen: { seen += 1 }), "precondition: nothing is in the way yet")
        let chat = Chat()
        chat.view.backgroundColor = .white
        navigation.pushViewController(chat, animated: false)
        spin(until: { chat.view.window != nil })
        XCTAssertTrue(chat.becomeFirstResponder(), "precondition: the chat screen is first responder")
        spin(until: { !knowing.isShowing }, timeout: 2)
        XCTAssertFalse(knowing.isShowing, "it goes as the bar comes")
        XCTAssertEqual(seen, 0, "under the bar nobody saw it")

        XCTAssertFalse(unknowing.show(plain, in: window), "a bar is docked: before any keyboard was seen")
        XCTAssertFalse(knowing.show(plain, in: window), "a bar is docked: after a keyboard went")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })
        XCTAssertTrue(chat.isFirstResponder, "the app's first responder is only asked, never changed")

        navigation.popViewController(animated: false)
        spin(until: { !chat.isFirstResponder }, timeout: 3)
        XCTAssertTrue(knowing.show(plain, in: window), "the chat screen is left")
    }

    /// Nothing tells of a bar that comes to the bottom of the screen: no keyboard notification,
    /// and not always a layout of the app's window. So the first responder is asked again at the
    /// moment a hint would be counted as seen.
    func testAHintUnderABarThatCameSilentlyIsNotCountedAsSeenAndGoes() throws {
        final class Composer: UIView {
            var bar: UIView?
            override var canBecomeFirstResponder: Bool { true }
            override var inputAccessoryView: UIView? { bar }
        }
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let composer = Composer(frame: CGRect(x: 0, y: 100, width: 10, height: 10))
        host.view.addSubview(composer)
        XCTAssertTrue(composer.becomeFirstResponder(), "precondition: the view is first responder, with no bar yet")
        spin(until: { false }, timeout: 0.3)
        let centre = NotificationCenter()
        let presenter = ShakeHintPresenter(notifications: centre)
        centre.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        addTeardownBlock { presenter.removeNow(); composer.resignFirstResponder() }
        presenter.reducesMotion = true
        presenter.seenAfter = 0.5
        presenter.stay = 30

        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }), "precondition: nothing is in the way yet")
        // Once the window's layout for the hint itself is through, the first responder has a bar,
        // and the window hears nothing of it.
        spin(until: { false }, timeout: 0.2)
        composer.bar = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 96))
        XCTAssertTrue(presenter.isShowing, "precondition: nothing told the presenter")
        spin(until: { !presenter.isShowing }, timeout: ShakeHintPresenter.slide + 2)
        XCTAssertEqual(seen, 0, "under the bar nobody saw it")
        XCTAssertFalse(presenter.isShowing, "and it goes when it would have been counted")
        XCTAssertTrue(composer.isFirstResponder, "the app's first responder is only asked, never changed")
    }

    /// A field whose input view is the app's own (a picker) has that at the bottom of the screen.
    func testNoHintComesWhileAFieldHasItsOwnInputView() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let centre = NotificationCenter()
        let presenter = ShakeHintPresenter(notifications: centre)
        centre.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        addTeardownBlock { presenter.removeNow() }
        let field = UITextField(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        field.inputView = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        host.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        addTeardownBlock { field.resignFirstResponder() }

        XCTAssertFalse(presenter.show(plain, in: window))
        field.resignFirstResponder()
        XCTAssertTrue(presenter.show(plain, in: window))
    }

    /// UIKit says where a keyboard will end. With a hardware keyboard that is past the bottom of
    /// the screen: nothing is in the way, and the hint stays. A keyboard that changes its frame
    /// to one on the screen takes the hint off.
    func testAKeyboardCountsByWhereItEnds() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let centre = NotificationCenter()
        let presenter = ShakeHintPresenter(notifications: centre)
        addTeardownBlock { presenter.removeNow() }
        let screen = UIScreen.main.bounds
        func post(_ name: Notification.Name, endingAt frame: CGRect) {
            centre.post(name: name, object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame)])
        }
        let offScreen = CGRect(x: 0, y: screen.maxY, width: screen.width, height: 300)
        let onScreen = CGRect(x: 0, y: screen.maxY - 300, width: screen.width, height: 300)

        XCTAssertTrue(presenter.show(plain, in: window))
        post(UIResponder.keyboardWillShowNotification, endingAt: offScreen)
        XCTAssertTrue(presenter.isShowing, "a keyboard that ends off the screen covers nothing")
        XCTAssertEqual(presenter.keyboardIsUp, false)

        post(UIResponder.keyboardWillChangeFrameNotification, endingAt: onScreen)
        XCTAssertFalse(presenter.isShowing, "it comes onto the screen: the hint goes")
        XCTAssertFalse(presenter.show(plain, in: window))

        // On its way out it is still there.
        post(UIResponder.keyboardWillChangeFrameNotification, endingAt: offScreen)
        XCTAssertFalse(presenter.show(plain, in: window), "until it is gone")
        centre.post(name: UIResponder.keyboardDidHideNotification, object: nil)
        XCTAssertTrue(presenter.show(plain, in: window))

        presenter.removeNow()
        post(UIResponder.keyboardWillShowNotification, endingAt: onScreen)
        XCTAssertFalse(presenter.show(plain, in: window), "a keyboard on the screen")
    }

    /// Some apps present their whole interface over a launch screen. What is presented, fills the
    /// window and hides what is under it is a screen like any other, whatever its presentation
    /// style. A sheet is not.
    func testAScreenPresentedOverTheWholeWindowGetsTheHintWhateverItsStyle() throws {
        let styles: [(String, UIModalPresentationStyle, Bool)] = [
            ("fullScreen", .fullScreen, true), ("overFullScreen", .overFullScreen, true),
            ("currentContext", .currentContext, true), ("overCurrentContext", .overCurrentContext, true),
            ("custom", .custom, true), ("pageSheet", .pageSheet, false), ("formSheet", .formSheet, false),
        ]
        for (name, style, comes) in styles {
            let root = showHostScreen()
            let window = try XCTUnwrap(self.window)
            let main = UITabBarController()
            main.viewControllers = [UIViewController()]
            main.view.backgroundColor = .white
            main.modalPresentationStyle = style
            root.present(main, animated: false)
            spin(until: { main.view.window != nil && !main.isBeingPresented })
            spin(until: { false }, timeout: 0.3)
            let fills = main.view.convert(main.view.bounds, to: window) == window.bounds
            // A form sheet fills the window of a phone on its side: then it is a screen there.
            let expected = style == .pageSheet || style == .formSheet ? fills : comes

            let presenter = ShakeHintPresenter(notifications: NotificationCenter())
            XCTAssertEqual(presenter.show(plain, in: window), expected, "\(name), fills the window: \(fills)")
            presenter.removeNow()
            if style == .pageSheet { XCTAssertFalse(fills, "precondition: a page sheet leaves some of the window") }

            root.dismiss(animated: false)
            spin(until: { root.presentedViewController == nil })
            window.isHidden = true
        }
    }

    /// A dialog that the app drew itself: presented over the whole window, see-through, its button
    /// at the bottom. The hint would lie on the button and take its tap, so none comes. Presented
    /// full screen or in the current context, UIKit takes away what is under it: a screen.
    func testNoHintComesOverASeeThroughDialogThatFillsTheWindow() throws {
        let backgrounds: [(String, UIColor?)] = [
            ("dimmed", UIColor.black.withAlphaComponent(0.4)), ("clear", .clear), ("none", nil),
        ]
        let styles: [(String, UIModalPresentationStyle, Bool)] = [
            ("overFullScreen", .overFullScreen, false), ("overCurrentContext", .overCurrentContext, false),
            ("custom", .custom, false), ("fullScreen", .fullScreen, true), ("currentContext", .currentContext, true),
        ]
        for (ground, colour) in backgrounds {
            for (name, style, comes) in styles {
                let root = showHostScreen()
                let window = try XCTUnwrap(self.window)
                let dialog = UIViewController()
                dialog.modalPresentationStyle = style
                dialog.view.backgroundColor = colour
                let confirm = UIButton(type: .system)
                confirm.setTitle("Delete account", for: .normal)
                confirm.backgroundColor = .white
                confirm.frame = CGRect(
                    x: 16, y: window.bounds.height - window.safeAreaInsets.bottom - 76, width: window.bounds.width - 32, height: 60
                )
                dialog.view.addSubview(confirm)
                root.present(dialog, animated: false)
                spin(until: { dialog.view.window != nil && !dialog.isBeingPresented })
                spin(until: { false }, timeout: 0.3)
                XCTAssertEqual(
                    dialog.view.convert(dialog.view.bounds, to: window), window.bounds, "precondition: it fills the window"
                )

                let presenter = ShakeHintPresenter(notifications: NotificationCenter())
                XCTAssertEqual(presenter.show(plain, in: window), comes, "\(name), background \(ground)")
                presenter.removeNow()

                // The same dialog faded as a whole, with an opaque background, lets the screen through too.
                if style == .overFullScreen {
                    dialog.view.backgroundColor = .white
                    XCTAssertTrue(presenter.show(plain, in: window), "precondition: opaque, it is a screen")
                    presenter.removeNow()
                    dialog.view.alpha = 0.9
                    XCTAssertFalse(presenter.show(plain, in: window), "\(name), faded as a whole")
                    presenter.removeNow()
                }

                root.dismiss(animated: false)
                spin(until: { root.presentedViewController == nil })
                window.isHidden = true
            }
        }
    }

    /// A presenter that is gone leaves no observer behind, and notifications from another thread
    /// do nothing.
    func testAPresenterThatIsGoneLeavesNoObserver() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let centre = NotificationCenter()
        var presenter: ShakeHintPresenter? = ShakeHintPresenter(notifications: centre)
        XCTAssertTrue(try XCTUnwrap(presenter).show(plain, in: window))

        let posted = expectation(description: "posted")
        DispatchQueue.global().async {
            for _ in 0..<200 {
                centre.post(name: UIResponder.keyboardWillShowNotification, object: nil)
                centre.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            }
            posted.fulfill()
        }
        wait(for: [posted], timeout: 10)
        XCTAssertEqual(presenter?.isShowing, true, "from another thread: nothing is touched")
        XCTAssertNil(presenter?.keyboardIsUp)

        presenter?.removeNow()
        // The centre holds an observer for as long as it is registered.
        weak var observer = presenter?.observers.first
        XCTAssertNotNil(observer, "precondition")
        presenter = nil
        XCTAssertNil(observer, "the centre has let go of it")
        centre.post(name: UIResponder.keyboardWillShowNotification, object: nil)
    }

    func testNoHintComesWhileTheAppIsNotInFront() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.appIsActive = { false }
        XCTAssertFalse(presenter.show(plain, in: window))
        XCTAssertFalse(presenter.isShowing)
        presenter.appIsActive = { true }
        XCTAssertTrue(presenter.show(plain, in: window))
    }

    /// The app is left with the hint up: it goes, so that the app doesn't come back with a hint
    /// that is about to leave.
    func testLeavingTheAppTakesTheHintOff() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        // A presenter and a notification centre of the test's own: posted on the app's centre,
        // "the app was left" is also heard by UIKit and SwiftUI, which then stop drawing.
        let center = NotificationCenter()
        let presenter = ShakeHintPresenter(notifications: center)
        presenter.reducesMotion = true
        presenter.seenAfter = 0.2
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }))

        center.post(name: UIApplication.didEnterBackgroundNotification, object: UIApplication.shared)

        XCTAssertFalse(presenter.isShowing)
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 0.5)
        XCTAssertEqual(seen, 0, "and it was not seen")
    }

    /// A window with no room for the hint (a sliver of Split View) gets none.
    func testNoHintComesInAWindowTooSmallForIt() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let frame = window.frame
        addTeardownBlock { window.frame = frame }
        window.frame = CGRect(x: 0, y: 0, width: 90, height: 300)
        window.layoutIfNeeded()
        XCTAssertFalse(presenter.show(plain, in: window), "90 points wide")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView }, "nothing of it is left there")

        window.frame = frame
        window.layoutIfNeeded()
        XCTAssertTrue(presenter.show(plain, in: window))
    }

    /// The app puts another root in its window (signed in, signed out). The hint came for the
    /// screen that was there, and UIKit puts the new root's views over it: it goes.
    func testTheHintGoesWhenTheAppPutsAnotherRootInItsWindow() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.stay = 30
        presenter.show(plain, in: window)
        XCTAssertTrue(presenter.isShowing)

        let next = UIViewController()
        next.view.backgroundColor = .white
        window.rootViewController = next
        spin(until: { !presenter.isShowing }, timeout: 3)

        XCTAssertFalse(presenter.isShowing, "gone with the root it came for")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView }, "not left under the new root")
    }

    // MARK: - When it counts as seen

    /// A hint counts as seen once it was in and in sight for a while. One that is cut short was
    /// not seen, and stays due.
    func testAHintIsSeenAfterAWhileInSight() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.seenAfter = 0.2
        presenter.stay = 30
        var seen = 0
        func wait() { spin(until: { false }, timeout: ShakeHintPresenter.slide + 0.5) }

        presenter.show(plain, in: window, onSeen: { seen += 1 })
        XCTAssertEqual(seen, 0, "not as it appears")
        wait()
        XCTAssertEqual(seen, 1, "in sight for long enough")
        wait()
        XCTAssertEqual(seen, 1, "once")

        seen = 0
        presenter.show(plain, in: window, onSeen: { seen += 1 })
        presenter.removeNow() // the reporter opened, the app turned the hint off
        wait()
        XCTAssertEqual(seen, 0, "taken off before anyone could read it")

        presenter.show(plain, in: window, onSeen: { seen += 1 })
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        wait()
        XCTAssertEqual(seen, 0, "a keyboard came up")
        NotificationCenter.default.post(name: UIResponder.keyboardDidHideNotification, object: nil)

        presenter.show(plain, in: window, onSeen: { seen += 1 })
        presenter.appIsActive = { false } // Control Centre, a call, the app switcher
        wait()
        XCTAssertEqual(seen, 0, "the app was not in front")
        presenter.appIsActive = { true }

        presenter.show(plain, in: window, onSeen: { seen += 1 })
        let cover = UIView(frame: window.bounds) // what UIKit puts in the window for a presented screen
        cover.backgroundColor = .white
        window.addSubview(cover)
        wait()
        cover.removeFromSuperview()
        XCTAssertEqual(seen, 0, "something of the app's lay over it")
    }

    // MARK: - 0.1.11: a notice that leaves the app alone

    /// A button of the app's in the bottom trailing corner, where the hint rests (a tab bar's
    /// last tab, a send button): while the hint is up, a touch there is the button's.
    func testATouchWhereTheHintIsGoesToTheAppsButtonUnderIt() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let button = UIButton(type: .system)
        button.frame = window.bounds.inset(by: window.safeAreaInsets).divided(atDistance: 120, from: .maxYEdge).slice
        host.view.addSubview(button)
        presenter.reducesMotion = true
        presenter.stay = 30
        XCTAssertTrue(presenter.show(plain, in: window))
        let hint = try XCTUnwrap(presenter.view)
        spin(until: { false }, timeout: 0.6) // faded in
        XCTAssertTrue(button.frame.contains(hint.frame), "precondition: the button is under the whole hint")

        for point in [
            CGPoint(x: hint.frame.midX, y: hint.frame.midY), CGPoint(x: hint.frame.minX + 3, y: hint.frame.minY + 3),
            CGPoint(x: hint.frame.maxX - 3, y: hint.frame.maxY - 3),
        ] {
            XCTAssertTrue(window.hitTest(point, with: nil) === button, "a touch at \(point), on the hint, is the app's button's")
        }
        XCTAssertNil(hint.hitTest(CGPoint(x: hint.bounds.midX, y: hint.bounds.midY), with: nil))
        XCTAssertTrue(presenter.isShowing, "and the hint stays, a notice")
        XCTAssertNil(host.presentedViewController, "no reporter")
    }

    /// A field for a one-time code that allows no edit menu refuses every action, so an action
    /// sent to no target passes it by. It is being edited before the presenter heard of any
    /// keyboard: the hint must not come beside the keyboard.
    func testNoHintComesWhileAFieldThatRefusesEveryActionIsEdited() throws {
        final class CodeField: UITextField {
            override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
        }
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let field = CodeField(frame: CGRect(x: 20, y: 120, width: 200, height: 40))
        host.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        addTeardownBlock { field.resignFirstResponder() }
        // A presenter made after the keyboard came: it has heard of none.
        let presenter = ShakeHintPresenter(notifications: NotificationCenter())
        addTeardownBlock { presenter.removeNow() }

        XCTAssertFalse(presenter.show(plain, in: window), "text is being edited")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertTrue(field.isFirstResponder, "the field is only asked, never changed")
        field.resignFirstResponder()
        XCTAssertTrue(presenter.show(plain, in: window), "nothing is being edited")
    }

    /// A window of the app's above its own (a cover for privacy at `.alert + 1`): the hint would
    /// be under it, seen by nobody, and counted as seen. None comes; one that is up is not counted.
    func testNoHintComesUnderAWindowOfTheAppsAboveAndOneThatIsUpIsNotSeen() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let scene = try XCTUnwrap(window.windowScene)
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        let screen = UIViewController()
        screen.view.backgroundColor = .black
        cover.rootViewController = screen
        addTeardownBlock { cover.isHidden = true }

        cover.isHidden = false
        spin(until: { false }, timeout: 0.2)
        XCTAssertFalse(presenter.show(plain, in: window), "a window of the app's lies over the corner")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView }, "nothing of it is left in the window")
        XCTAssertTrue(window.isKeyWindow, "precondition: the hint's window is still the key window")

        cover.isHidden = true
        presenter.reducesMotion = true
        presenter.seenAfter = 0.2
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }), "with nothing over it")
        cover.isHidden = false
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 0.6)
        XCTAssertEqual(seen, 0, "covered, it was not seen")
    }

    /// A view the app puts in its window over its screens (a loading indicator, a dimming view):
    /// the hint would be drawn over it.
    func testNoHintComesOverAViewTheAppPutOverItsScreen() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let dimming = UIView(frame: window.bounds)
        dimming.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        window.addSubview(dimming)
        addTeardownBlock { dimming.removeFromSuperview() }

        XCTAssertFalse(presenter.show(plain, in: window), "over a dimming view")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })

        // One in another part of the window is in nobody's way.
        dimming.frame = CGRect(x: 0, y: 0, width: window.bounds.width, height: 100)
        XCTAssertTrue(presenter.show(plain, in: window), "a view at the top")
        presenter.removeNow()
        dimming.isHidden = true
        dimming.frame = window.bounds
        XCTAssertTrue(presenter.show(plain, in: window), "a hidden one")
    }

    /// The window's own views keep their places while the hint is up: code that reads
    /// `window.subviews.first` gets what it put there. Nothing of the SDK's stays however the
    /// hint leaves.
    func testTheHintKeepsTheWindowsOwnOrderAndLeavesNothingBehind() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let before = window.subviews
        XCTAssertTrue(host.view.isDescendant(of: try XCTUnwrap(before.first)), "precondition: the screen is first")
        presenter.reducesMotion = true

        for leave in ["removeNow", "takeOut", "removeFromSuperview", "byItself"] {
            presenter.stay = leave == "byItself" ? 0.2 : 30
            XCTAssertTrue(presenter.show(plain, in: window), leave)
            XCTAssertTrue(window.subviews.prefix(before.count).elementsEqual(before, by: ===), "\(leave): the window's views first, in their order")
            XCTAssertTrue(window.subviews.last is ShakeHintView, leave)
            switch leave {
            case "removeNow": presenter.removeNow()
            case "takeOut": ShakeHintView.takeOut(of: window) // the screenshot's way
            case "removeFromSuperview": presenter.view?.removeFromSuperview()
            default: spin(until: { !presenter.isShowing }, timeout: 3)
            }
            XCTAssertTrue(window.subviews.elementsEqual(before, by: ===), "\(leave): nothing of the SDK's is left")
        }
    }

    /// A damaged file (or one written by hand) gives the view no radius outside its range and no
    /// half-pair of colours, as the server's answer can't.
    func testAConfigReadBackFromADamagedFileIsCheckedAsTheServersIs() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("catchdev-hint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let configuration = Configuration(apiKey: "ck_damaged", endpoint: URL(string: "https://api.example.com")!)
        let destination = try String(decoding: JSONEncoder().encode(OutboxDestination(configuration: configuration)), as: UTF8.self)

        for (radius, colours, expected) in [
            ("-1e300", ##""backgroundColor":"#FF00FF","textColor":"#00FF00""##, 14.0),
            ("1e300", ##""backgroundColor":"#FF00FF""##, 14.0),
            ("25", ##""backgroundColor":"red","textColor":"#00FF00""##, 14.0),
            ("\"x\"", "", 14.0),
            ("4", ##""backgroundColor":"#FF00FF","textColor":"#00FF00""##, 4.0),
        ] {
            let file = dir.appendingPathComponent("\(UUID().uuidString).json")
            let body = #"{"cached":{"destination":"# + destination + #","fetchedAt":0,"config":{"enabled":true,"cornerRadius":"#
                + radius + (colours.isEmpty ? "" : "," + colours) + "}}}"
            try Data(body.utf8).write(to: file)
            let config = try XCTUnwrap(ShakeHint(file: file).config(for: configuration), "the record is read: \(body)")
            XCTAssertEqual(config.cornerRadius, expected, radius)
            let both = colours.contains("backgroundColor") && colours.contains(##""textColor":"#00FF00""##) && !colours.contains("red")
            XCTAssertEqual(config.backgroundColor != nil, both, colours)
            XCTAssertEqual(config.textColor != nil, both, colours)
        }
    }

    /// Two scenes in front on an iPad, in any order: the hint goes in the one with the key window.
    func testTheHostWindowIsTheKeyWindowOfWhicheverSceneInFrontHasIt() throws {
        showHostScreen()
        let key = try XCTUnwrap(self.window)
        XCTAssertTrue(key.isKeyWindow, "precondition")
        let scene = try XCTUnwrap(key.windowScene)
        let other = UIWindow(windowScene: scene)
        other.isHidden = false
        addTeardownBlock { other.isHidden = true }
        XCTAssertFalse(other.isKeyWindow, "precondition")

        XCTAssertTrue(ShakeHintPresenter.hostWindow(among: [(true, [other]), (true, [key])]) === key, "the key window is in the second scene")
        XCTAssertTrue(ShakeHintPresenter.hostWindow(among: [(true, [key]), (true, [other])]) === key)
        XCTAssertNil(ShakeHintPresenter.hostWindow(among: [(false, [key]), (true, [other])]), "a scene in the background is no host")
        XCTAssertNil(ShakeHintPresenter.hostWindow(among: []))
    }

    // MARK: - 0.1.11, second review

    /// A real keyboard comes and goes. UIKit keeps its windows in the scene, above the app's, from
    /// then on: they are not a window of the app's over the hint.
    func testTheHintStillComesAfterARealKeyboardCameAndWent() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let field = UITextField(frame: CGRect(x: 20, y: 140, width: 200, height: 40))
        host.view.addSubview(field)
        var shown = false, hidden = false
        let up = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidShowNotification, object: nil, queue: nil) { _ in shown = true }
        let down = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: nil) { _ in hidden = true }
        addTeardownBlock { NotificationCenter.default.removeObserver(up); NotificationCenter.default.removeObserver(down) }
        XCTAssertTrue(field.becomeFirstResponder())
        spin(until: { shown }, timeout: 5)
        try XCTSkipUnless(shown, "this simulator shows no keyboard on screen")
        XCTAssertFalse(presenter.show(plain, in: window), "precondition: the keyboard is up")
        field.resignFirstResponder()
        spin(until: { hidden }, timeout: 5)
        spin(until: { false }, timeout: 0.5)

        let systemWindows = (window.windowScene?.windows ?? []).filter { $0 !== window && !$0.isHidden && $0.windowLevel > window.windowLevel }
        XCTAssertTrue(presenter.show(plain, in: window), "the keyboard is gone; above the app: \(systemWindows.map { type(of: $0) })")
    }

    /// A see-through container that lets touches through, kept over the app's screens for good (a
    /// host for toasts, another SDK's overlay), is in nobody's way. What it holds over the hint's
    /// corner, or a touch it takes there, is.
    func testAClearContainerThatLetsTouchesThroughDoesNotKeepTheHintAway() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let overlay = UIView(frame: window.bounds)
        overlay.backgroundColor = .clear
        overlay.isUserInteractionEnabled = false
        window.addSubview(overlay)
        addTeardownBlock { overlay.removeFromSuperview() }
        XCTAssertTrue(presenter.show(plain, in: window), "a clear container that takes no touches")
        presenter.removeNow()

        // A toast in it, at the top: still in nobody's way.
        let toast = UILabel(frame: CGRect(x: 20, y: 80, width: 200, height: 40))
        toast.text = "Saved"
        toast.backgroundColor = .darkGray
        overlay.addSubview(toast)
        XCTAssertTrue(presenter.show(plain, in: window), "a toast at the top")
        presenter.removeNow()

        // A loading indicator in it, over the whole window: in the way.
        let hud = UIView(frame: overlay.bounds)
        hud.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        overlay.addSubview(hud)
        XCTAssertFalse(presenter.show(plain, in: window), "a dimming view inside the container")
        hud.removeFromSuperview()

        // A clear view that takes the touch where the hint would be (one that closes a menu at a
        // tap anywhere): in the way too.
        let catcher = UIView(frame: window.bounds)
        catcher.backgroundColor = .clear
        window.addSubview(catcher)
        addTeardownBlock { catcher.removeFromSuperview() }
        XCTAssertFalse(presenter.show(plain, in: window), "a clear view that takes touches there")
    }

    /// While the hint is up the app adds views over it. A clear one that lets touches through
    /// hides nothing: the hint is seen. One that dims the screen hides it: it is not.
    func testAViewAddedOverTheHintCountsOnlyWhenItIsInTheWay() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.seenAfter = 0.4
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }))
        let overlay = UIView(frame: window.bounds)
        overlay.backgroundColor = .clear
        overlay.isUserInteractionEnabled = false
        window.addSubview(overlay)
        addTeardownBlock { overlay.removeFromSuperview() }
        spin(until: { seen > 0 }, timeout: ShakeHintPresenter.slide + 1)
        XCTAssertEqual(seen, 1, "only a clear view that takes no touches lies over it")

        presenter.removeNow()
        overlay.removeFromSuperview()
        seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }))
        let dimming = UIView(frame: window.bounds)
        dimming.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        dimming.isUserInteractionEnabled = false
        window.addSubview(dimming)
        addTeardownBlock { dimming.removeFromSuperview() }
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 1)
        XCTAssertEqual(seen, 0, "a dimming view over it")
    }

    /// A window of the app's at the same level as the host window, shown after it, lies over it
    /// (a cover for privacy made at the window's own level). No hint comes under it, and a hint
    /// it comes over is not seen.
    func testAWindowAtTheSameLevelShownAfterTheHostWindowCoversTheHint() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let scene = try XCTUnwrap(window.windowScene)
        let cover = UIWindow(windowScene: scene)
        let black = UIViewController()
        black.view.backgroundColor = .black
        cover.rootViewController = black
        addTeardownBlock { cover.isHidden = true }

        presenter.reducesMotion = true
        presenter.seenAfter = 0.4
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }))
        cover.isHidden = false
        XCTAssertTrue(window.isKeyWindow, "precondition: the host window is still the key one")
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 1)
        XCTAssertEqual(seen, 0, "hidden under the window shown after it")

        presenter.removeNow()
        XCTAssertFalse(presenter.show(plain, in: window), "no hint under it")
        cover.isHidden = true
        XCTAssertTrue(presenter.show(plain, in: window), "once it is gone, the hint comes")
    }

    /// Which of two windows at the same level is in front is what UIKit did last: the scene's
    /// list keeps the order they were made in. `makeKeyAndVisible()` brings a window to the
    /// front, even one that is already visible and key; `makeKey()` alone doesn't.
    func testTheWindowInFrontIsTheOneLastMadeKeyAndVisible() throws {
        showHostScreen()
        let main = try XCTUnwrap(self.window)
        let scene = try XCTUnwrap(main.windowScene)
        let later = UIWindow(windowScene: scene)
        let red = UIViewController()
        red.view.backgroundColor = .red
        later.rootViewController = red
        later.isHidden = false
        addTeardownBlock { later.isHidden = true }
        spin(until: { false }, timeout: 0.3)
        XCTAssertTrue(main.isKeyWindow, "precondition")
        XCTAssertFalse(presenter.show(plain, in: main), "the window shown later is in front")

        main.makeKeyAndVisible()
        spin(until: { false }, timeout: 0.3)
        presenter.reducesMotion = true
        presenter.seenAfter = 0.4
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: main, onSeen: { seen += 1 }), "made key and visible again, it is in front")
        spin(until: { seen > 0 }, timeout: ShakeHintPresenter.slide + 1)
        XCTAssertEqual(seen, 1, "and the hint in it is seen")
        presenter.removeNow()

        later.makeKey()
        spin(until: { false }, timeout: 0.3)
        main.makeKey()
        XCTAssertTrue(presenter.show(plain, in: main), "made key alone, the other window stays behind")
        presenter.removeNow()

        later.makeKeyAndVisible()
        main.makeKey()
        spin(until: { false }, timeout: 0.3)
        XCTAssertFalse(presenter.show(plain, in: main), "made key and visible, the other window is in front")
    }

    /// A window that came to the front since which window is in front was first noted is in
    /// front of one that last came to the front before, whatever the scene's list says. Both ways:
    /// the other window noted and the host not, then the host noted and the other not.
    func testAWindowNotedInFrontIsInFrontOfOneThatCameBefore() throws {
        WindowOrder.uninstall()
        addTeardownBlock { WindowOrder.install() }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func redWindow() -> UIWindow {
            let other = UIWindow(windowScene: scene)
            let red = UIViewController()
            red.view.backgroundColor = .red
            other.rootViewController = red
            other.isHidden = false
            addTeardownBlock { other.isHidden = true }
            return other
        }

        // Made first, the other window is before the host window in the scene's list.
        let earlier = redWindow()
        showHostScreen()
        let main = try XCTUnwrap(self.window)
        XCTAssertTrue(presenter.show(plain, in: main), "precondition: shown last, the host window is in front")
        presenter.removeNow()
        earlier.isHidden = true
        earlier.isHidden = false
        spin(until: { false }, timeout: 0.3)
        XCTAssertFalse(presenter.show(plain, in: main), "shown again since, the other window is in front")
        earlier.isHidden = true
        main.isHidden = true

        WindowOrder.uninstall()
        showHostScreen()
        let host = try XCTUnwrap(self.window)
        _ = redWindow()
        spin(until: { false }, timeout: 0.3)
        WindowOrder.install()
        host.makeKeyAndVisible()
        spin(until: { false }, timeout: 0.3)
        XCTAssertTrue(presenter.show(plain, in: host), "made key and visible since, the host window is in front")
    }

    /// Shape layers that draw nothing are in nobody's way: one with neither a fill nor a line,
    /// and one that clips to bounds of no size.
    func testShapeLayersThatDrawNothingAreInNobodysWay() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let holder = UIView(frame: window.bounds)
        holder.isUserInteractionEnabled = false
        let shape = CAShapeLayer()
        shape.path = UIBezierPath(rect: CGRect(x: window.bounds.maxX - 220, y: window.bounds.maxY - 220, width: 220, height: 220)).cgPath
        shape.fillColor = nil
        holder.layer.addSublayer(shape)
        window.addSubview(holder)
        addTeardownBlock { holder.removeFromSuperview() }
        XCTAssertTrue(presenter.show(plain, in: window), "no fill and no line")
        presenter.removeNow()

        shape.fillColor = UIColor.red.cgColor
        shape.masksToBounds = true
        XCTAssertTrue(presenter.show(plain, in: window), "clipped to bounds of no size")
        presenter.removeNow()

        shape.masksToBounds = false
        XCTAssertFalse(presenter.show(plain, in: window), "control: filled red, it is over the corner")
    }

    /// A shape layer with no path and no fill still draws over the corner what any layer draws:
    /// a border, contents, a shadow, a sublayer. No hint comes over any of them.
    func testShapeLayersThatDrawLikeAnyLayerKeepTheHintAway() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let red = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let ways: [(String, (CAShapeLayer) -> Void)] = [
            ("a border", { $0.borderWidth = 20; $0.borderColor = UIColor.red.cgColor }),
            ("contents", { $0.contents = red.cgImage }),
            ("a shadow", { $0.shadowPath = UIBezierPath(rect: $0.bounds).cgPath; $0.shadowOpacity = 1; $0.shadowColor = UIColor.red.cgColor }),
            ("a sublayer", { shape in
                let sublayer = CALayer()
                sublayer.frame = shape.bounds
                sublayer.backgroundColor = UIColor.red.cgColor
                shape.addSublayer(sublayer)
            }),
        ]
        for (name, draw) in ways {
            let holder = UIView(frame: window.bounds)
            holder.isUserInteractionEnabled = false
            let shape = CAShapeLayer()
            shape.frame = CGRect(x: window.bounds.maxX - 220, y: window.bounds.maxY - 220, width: 220, height: 220)
            shape.fillColor = nil
            holder.layer.addSublayer(shape)
            window.addSubview(holder)
            XCTAssertTrue(presenter.show(plain, in: window), "precondition, before \(name): it draws nothing yet")
            presenter.removeNow()
            draw(shape)
            XCTAssertFalse(presenter.show(plain, in: window), "a shape layer with \(name) over the corner")
            presenter.removeNow()
            holder.removeFromSuperview()
        }
    }

    /// A shape layer added with no frame, as apps often do: its path draws outside its empty
    /// bounds, over the hint's corner.
    func testNoHintComesOverAShapeLayerWithNoFrame() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let holder = UIView(frame: window.bounds)
        holder.isUserInteractionEnabled = false
        let block = CAShapeLayer()
        block.path = UIBezierPath(rect: CGRect(x: window.bounds.maxX - 220, y: window.bounds.maxY - 220, width: 220, height: 220)).cgPath
        block.fillColor = UIColor.red.cgColor
        XCTAssertEqual(block.frame, .zero, "precondition: no frame")
        holder.layer.addSublayer(block)
        window.addSubview(holder)
        addTeardownBlock { holder.removeFromSuperview() }
        XCTAssertFalse(presenter.show(plain, in: window), "a red block drawn by a shape layer with no frame")

        block.path = UIBezierPath(rect: CGRect(x: 0, y: 0, width: 100, height: 60)).cgPath
        XCTAssertTrue(presenter.show(plain, in: window), "drawn in the top corner, it is in nobody's way")
    }

    final class GradientView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }

    /// Covers an app draws with layers alone, not a background colour: a shape layer, a view
    /// whose layer is a gradient.
    func testNoHintComesOverACoverDrawnWithLayers() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        let shape = UIView(frame: window.bounds)
        shape.isUserInteractionEnabled = false
        let block = CAShapeLayer()
        block.path = UIBezierPath(rect: CGRect(x: window.bounds.maxX - 220, y: window.bounds.maxY - 220, width: 220, height: 220)).cgPath
        block.fillColor = UIColor.red.cgColor
        block.frame = window.bounds
        shape.layer.addSublayer(block)
        window.addSubview(shape)
        XCTAssertFalse(presenter.show(plain, in: window), "a red block drawn by a shape layer")
        shape.removeFromSuperview()

        let gradient = GradientView(frame: window.bounds)
        gradient.isUserInteractionEnabled = false
        (gradient.layer as? CAGradientLayer)?.colors = [UIColor.black.withAlphaComponent(0.6).cgColor, UIColor.black.cgColor]
        window.addSubview(gradient)
        XCTAssertFalse(presenter.show(plain, in: window), "a dimming gradient")
        gradient.removeFromSuperview()

        XCTAssertTrue(presenter.show(plain, in: window), "with both gone, the hint comes")
    }

    /// A navigation controller presented over the full screen or over the current context, with
    /// an opaque screen in it, is a screen like any other: its own view has no colour, its
    /// child's does. With a see-through child it is a dialog, and no hint comes.
    func testANavigationControllerPresentedOverTheScreenWithAnOpaqueScreenGetsTheHint() throws {
        let root = showHostScreen()
        let window = try XCTUnwrap(self.window)
        for style in [UIModalPresentationStyle.overFullScreen, .overCurrentContext] {
            for opaque in [true, false] {
                let screen = UIViewController()
                screen.view.backgroundColor = opaque ? .systemBackground : UIColor.black.withAlphaComponent(0.4)
                let navigation = UINavigationController(rootViewController: screen)
                navigation.modalPresentationStyle = style
                root.present(navigation, animated: false)
                spin(until: { navigation.view.window != nil && !navigation.isBeingPresented })
                spin(until: { false }, timeout: 0.3)
                XCTAssertEqual(presenter.show(plain, in: window), opaque, "style \(style.rawValue), opaque \(opaque)")
                presenter.removeNow()
                root.dismiss(animated: false)
                spin(until: { root.presentedViewController == nil })
            }
        }
    }

    /// The hint is in a window that is then hidden (a cover that was made the key window, gone
    /// again): nobody saw it.
    func testAHintInAWindowThatIsHiddenIsNotSeen() throws {
        showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.seenAfter = 0.3
        presenter.stay = 30
        var seen = 0
        XCTAssertTrue(presenter.show(plain, in: window, onSeen: { seen += 1 }))
        window.isHidden = true
        spin(until: { false }, timeout: ShakeHintPresenter.slide + 0.7)
        XCTAssertEqual(seen, 0, "its window was hidden")
    }

    /// VoiceOver reads the hint, and a double tap on it does nothing. Were `accessibilityActivate()`
    /// to answer `false`, VoiceOver would tap the hint's centre, and so the app's button under it.
    func testAVoiceOverDoubleTapOnTheHintDoesNothing() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        var taps = 0
        let button = UIButton(type: .system, primaryAction: UIAction { _ in taps += 1 })
        button.frame = window.bounds.inset(by: window.safeAreaInsets).divided(atDistance: 120, from: .maxYEdge).slice
        host.view.addSubview(button)
        presenter.reducesMotion = true
        presenter.stay = 30
        XCTAssertTrue(presenter.show(plain, in: window))
        let hint = try XCTUnwrap(presenter.view)

        XCTAssertTrue(hint.accessibilityActivate(), "handled, so VoiceOver taps nothing in its place")
        XCTAssertEqual(taps, 0, "the app's button under it was not activated")
        XCTAssertTrue(presenter.isShowing, "and the hint is as it was")
        XCTAssertNil(host.presentedViewController, "no reporter")
        XCTAssertFalse(hint.accessibilityTraits.contains(.button), "VoiceOver says nothing of a double tap")
    }

    /// The screenshot is of the window the hint chooses: the key window of whichever scene in
    /// front has it, so that the hint is taken out of the window that is captured.
    func testTheScreenshotIsOfTheWindowTheHintChooses() throws {
        showHostScreen()
        let key = try XCTUnwrap(self.window)
        let other = UIWindow(windowScene: try XCTUnwrap(key.windowScene))
        other.isHidden = false
        addTeardownBlock { other.isHidden = true }
        XCTAssertTrue(key.isKeyWindow && !other.isKeyWindow, "precondition")

        XCTAssertTrue(ScreenshotCapturer.window(among: [(true, [other]), (true, [key])]) === key, "the key window is in the second scene")
        XCTAssertTrue(ScreenshotCapturer.window(among: [(false, [other, key])]) === key, "not active: the key window still")
        XCTAssertTrue(ScreenshotCapturer.window(among: [(false, [other])]) === other, "not active and no key window: the first")
        XCTAssertTrue(ScreenshotCapturer.window() === ShakeHintPresenter.hostWindow())
    }

    // MARK: - Never in a screenshot

    /// The hint is in the window a screenshot is taken of. This is what the next test is about.
    func testAScreenshotTakenWhileTheHintIsUpShowsIt() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.show(styled, in: window)
        spin(until: { false }, timeout: 0.6) // faded in
        let withHint = try XCTUnwrap(ScreenshotCapturer.capture())
        XCTAssertGreaterThan(try hintPixels(in: withHint), 500, "precondition: the hint is in a screenshot of the window")

        presenter.removeNow()
        var after: UIImage?
        ScreenshotCapturer.captureOnceShown { after = $0 }
        spin(until: { after != nil })
        XCTAssertEqual(try hintPixels(in: try XCTUnwrap(after)), 0, "taken off, it is in none")
    }

    /// Whoever put a hint in the window, the reporter's screenshot is without it: one that another
    /// presenter shows, and one that comes while the reporter waits for the screen.
    func testAHintOfAnyPresenterIsNotInTheReportersScreenshot() throws {
        _ = showHostScreen()
        let window = try XCTUnwrap(self.window)
        let other = ShakeHintPresenter(notifications: NotificationCenter())
        addTeardownBlock { other.removeNow() }
        other.reducesMotion = true
        other.show(styled, in: window)
        spin(until: { false }, timeout: 0.6) // faded in
        XCTAssertGreaterThan(try hintPixels(in: try XCTUnwrap(ScreenshotCapturer.capture())), 500, "precondition")

        var shot: UIImage?
        ScreenshotCapturer.captureOnceShown { shot = $0 }
        spin(until: { shot != nil })
        XCTAssertEqual(try hintPixels(in: try XCTUnwrap(shot)), 0, "a hint that was up as the reporter was asked for")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView }, "it was taken out of the window")

        // One that comes a moment after the reporter was asked for. With Reduce Motion off it is
        // opaque from its first frame, at the edge of the window.
        shot = nil
        other.reducesMotion = false
        ScreenshotCapturer.captureOnceShown { shot = $0 }
        DispatchQueue.main.async { other.show(self.styled, in: window) }
        spin(until: { shot != nil })
        XCTAssertEqual(try hintPixels(in: try XCTUnwrap(shot)), 0, "a hint that came while the reporter waited")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })

        // One that is in the window, whole, from just after the first frame the reporter waited:
        // taken out in the second, the screen still shows it then.
        final class Late: NSObject {
            var add: (() -> Void)?
            @objc func frame(_ link: CADisplayLink) {
                link.invalidate()
                add?()
            }
        }
        shot = nil
        let late = Late()
        late.add = {
            let hint = ShakeHintView()
            hint.frame = CGRect(origin: CGPoint(x: 60, y: 300), size: ShakeHintView.size)
            window.addSubview(hint)
        }
        ScreenshotCapturer.captureOnceShown { shot = $0 }
        CADisplayLink(target: late, selector: #selector(Late.frame(_:))).add(to: .main, forMode: .common)
        spin(until: { shot != nil })
        XCTAssertEqual(try hintPixels(in: try XCTUnwrap(shot)), 0, "a hint that was whole in the window after the first frame")
        XCTAssertFalse(window.subviews.contains { $0 is ShakeHintView })
    }

    /// `presentReporter()` (and a shake, which calls it) takes the hint off before it captures the
    /// screen: the screenshot the reporter opens with has no hint in it.
    func testTheReporterTakesTheHintOffBeforeItsScreenshot() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.reducesMotion = true
        presenter.show(styled, in: window)
        spin(until: { false }, timeout: 0.6)
        XCTAssertGreaterThan(try hintPixels(in: try XCTUnwrap(ScreenshotCapturer.capture())), 500, "precondition")

        CatchDev.presentReporter()
        spin(until: { (host.presentedViewController as? ReporterContainer)?.reporter?.isViewLoaded == true })

        XCTAssertFalse(presenter.isShowing, "the hint is gone")
        let container = try XCTUnwrap(host.presentedViewController as? ReporterContainer, "the reporter did not open")
        let screenshot = try XCTUnwrap(container.reporter?.originalScreenshot, "the reporter has no screenshot")
        XCTAssertEqual(try hintPixels(in: screenshot), 0, "the reporter's screenshot has no hint in it")
        spin(until: { !container.isBeingPresented })
    }

    func testAShakeTakesTheHintOffToo() throws {
        let host = showHostScreen()
        let window = try XCTUnwrap(self.window)
        presenter.show(styled, in: window)

        window.motionEnded(.motionShake, with: nil)
        spin(until: { (host.presentedViewController as? ReporterContainer)?.reporter?.isViewLoaded == true })

        XCTAssertFalse(presenter.isShowing)
        let container = try XCTUnwrap(host.presentedViewController as? ReporterContainer, "the shake did not open the reporter")
        XCTAssertEqual(try hintPixels(in: try XCTUnwrap(container.reporter?.originalScreenshot)), 0)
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

        presenter.show(plain, in: window)
        CatchDev.isShakeHintEnabled = false
        XCTAssertFalse(presenter.isShowing, "isShakeHintEnabled = false")
        CatchDev.isShakeHintEnabled = true

        presenter.show(plain, in: window)
        CatchDev.isShakeToReportEnabled = false
        XCTAssertFalse(presenter.isShowing, "isShakeToReportEnabled = false: there is nothing to hint at")
    }
}

private extension UIView {
    func firstSubview<T: UIView>(of type: T.Type) -> T? {
        for subview in subviews {
            if let found = subview as? T ?? subview.firstSubview(of: type) { return found }
        }
        return nil
    }
}
