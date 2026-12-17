import SwiftUI
import XCTest
@_spi(CatchDevTesting) import CatchDev

/// A view the app masks has an opaque block over it in the screenshot the reporter takes, before
/// anyone sees the screenshot: `CatchDev.mask(_:)` in UIKit, `catchdevMask(_:)` in SwiftUI. Each
/// test shows a white screen with a red view (the one to hide) over a blue one in the key window,
/// captures it as the reporter does, and reads the pixels.
final class ScreenshotMaskTests: XCTestCase {
    private var window: UIWindow?
    private var otherWindow: UIWindow?

    override func tearDown() {
        if let host = window?.rootViewController, host.presentedViewController != nil {
            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
            spin(until: { false }, timeout: 0.3)
        }
        window?.isHidden = true
        window = nil
        otherWindow?.isHidden = true
        otherWindow = nil
        super.tearDown()
    }

    // MARK: - UIKit

    func testAMaskedViewIsCoveredAndTheViewsAroundItAreNot() throws {
        let screen = showScreen()

        CatchDev.mask(screen.secret)
        let shot = try screenshot()

        try assertIsTheBlock(shot, over: place(of: screen.secret), "the masked view")
        try assertIs(shot, blue, over: place(of: screen.neighbour), "the view under it")
        try assertIs(shot, white, over: place(of: screen.secret).offsetBy(dx: 120, dy: 0), "the screen beside it")
    }

    /// What the user sees in the reporter, and what is uploaded, is that screenshot.
    func testTheReporterOpensWithTheBlockInItsScreenshot() throws {
        let screen = showScreen()
        let secret = place(of: screen.secret), neighbour = place(of: screen.neighbour)
        CatchDev.mask(screen.secret)

        CatchDev.presentReporter()
        let shot = try reporterScreenshot(over: try XCTUnwrap(window?.rootViewController))

        try assertIsTheBlock(shot, over: secret, "the masked view")
        try assertIs(shot, blue, over: neighbour, "the view under it")
    }

    func testAnUnmaskedViewIsInTheScreenshotAgain() throws {
        let screen = showScreen()
        CatchDev.mask(screen.secret)
        try assertIsTheBlock(try screenshot(), over: place(of: screen.secret), "precondition: masked")

        CatchDev.unmask(screen.secret)

        try assertIs(try screenshot(), red, over: place(of: screen.secret), "the view, unmasked")
    }

    /// What a masked view's subviews draw outside its bounds is on the screen too.
    func testASubviewThatReachesOutsideTheMaskedViewIsCovered() throws {
        let screen = showScreen()
        let tail = UIView(frame: CGRect(x: 100, y: 10, width: 60, height: 40))
        tail.backgroundColor = .green
        screen.secret.addSubview(tail)

        CatchDev.mask(screen.secret)
        let shot = try screenshot()

        try assertIsTheBlock(shot, over: place(of: tail), "the subview, in the view and outside it")
        try assertIs(shot, white, over: place(of: tail).offsetBy(dx: 70, dy: 0), "the screen beside it")
    }

    /// A block where nothing is drawn would hide what is drawn there instead.
    func testAViewThatIsNotDrawnHasNoBlock() throws {
        let screen = showScreen()
        CatchDev.mask(screen.secret)
        try assertIsTheBlock(try screenshot(), over: place(of: screen.secret), "precondition: masked")

        screen.box.isHidden = true
        try assertNoBlock(try screenshot(), over: place(of: screen.secret), "in a hidden view")

        screen.box.isHidden = false
        screen.box.alpha = 0
        try assertNoBlock(try screenshot(), over: place(of: screen.secret), "in a transparent view")

        screen.box.alpha = 1
        screen.secret.isHidden = true
        try assertNoBlock(try screenshot(), over: place(of: screen.secret), "hidden itself")
    }

    /// The SDK holds a masked view weakly: masking it doesn't keep it alive, and once it is gone it
    /// leaves no block behind.
    func testAMaskedViewThatIsDeallocatedIsNotKept() throws {
        let screen = showScreen()
        let place = place(of: screen.secret)
        weak var gone: UIView?
        autoreleasepool {
            let view = UIView(frame: screen.secret.frame)
            view.backgroundColor = .green
            screen.box.addSubview(view)
            CatchDev.mask(view)
            gone = view
            view.removeFromSuperview()
        }
        spin(until: { gone == nil }, timeout: 2)

        XCTAssertNil(gone, "masking a view must not keep it alive")
        try assertIs(try screenshot(), red, over: place, "where it was, the view under it")
    }

    /// The screenshot is of the key window. A view in another window at the same place isn't in it,
    /// and its block would hide what the key window shows there.
    func testAMaskedViewInAnotherWindowHasNoBlock() throws {
        let screen = showScreen()
        let key = try XCTUnwrap(window)
        let other = UIWindow(windowScene: try XCTUnwrap(key.windowScene))
        other.frame = key.frame
        let elsewhere = UIView(frame: place(of: screen.secret))
        elsewhere.backgroundColor = .green
        other.addSubview(elsewhere)
        other.isHidden = false
        otherWindow = other
        XCTAssertTrue(key.isKeyWindow, "precondition: the screen's window is the key window")

        CatchDev.mask(elsewhere)

        try assertIs(try screenshot(), red, over: place(of: screen.secret), "the key window's own view")
    }

    /// The screenshot is of the screen, which shows a view on its way while an animation moves it. Its
    /// frame is already where it ends up.
    func testAViewThatIsMovingIsCoveredWhereTheScreenShowsIt() throws {
        let screen = showScreen()
        let start = place(of: screen.secret)
        CatchDev.mask(screen.secret)

        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) {
            screen.secret.frame.origin.x += 100
        }
        let shot = try screenshot()

        // Seconds into a minute: the screen has moved the view a few points at most.
        try assertIsTheBlock(shot, over: start.insetBy(dx: 10, dy: 0), "where the screen shows it")
        try assertIsTheBlock(shot, over: place(of: screen.secret), "where it ends up")
        // The screen can show a view in an animation a frame behind where its layers say.
        try assertIsTheBlock(shot, over: CGRect(x: start.minX - 3, y: start.minY, width: 3, height: start.height), "a few points behind it")
    }

    /// Fully transparent once the animation ends, and still on the screen until then.
    func testAViewThatIsFadingOutIsCovered() throws {
        let screen = showScreen()
        CatchDev.mask(screen.secret)

        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) {
            screen.secret.alpha = 0
        }

        try assertIsTheBlock(try screenshot(), over: place(of: screen.secret), "the view, fading")
    }

    /// Partly transparent is drawn: what the screen shows of the view, it shows faintly.
    func testAViewThatIsPartlyTransparentIsCovered() throws {
        let screen = showScreen()
        CatchDev.mask(screen.secret)

        screen.secret.alpha = 0.3
        try assertIsTheBlock(try screenshot(), over: place(of: screen.secret), "the view, at alpha 0.3")

        screen.secret.alpha = 1
        screen.box.alpha = 0.3
        try assertIsTheBlock(try screenshot(), over: place(of: screen.secret), "in a view at alpha 0.3")
    }

    /// The block is rounded out to whole points. Where the view's edge falls inside a pixel, a block
    /// only as large as the view would cover that pixel in part, and leave some of the view in it.
    func testAViewBetweenPixelsIsCoveredToItsEdges() throws {
        let screen = showScreen()
        screen.secret.frame = CGRect(x: 20.4, y: 20.7, width: 120.3, height: 50.2)
        CatchDev.mask(screen.secret)

        let shot = try screenshot()

        let around = place(of: screen.secret).insetBy(dx: -3, dy: -3)
        XCTAssertEqual(try count(in: shot, over: around, where: isReddish), 0, "pixels with some of the view's red in them")
    }

    /// The screen shows a view that an animation shrinks at its old size until the animation ends, and
    /// one that collapses to nothing as well. Its frame is already of the size it ends up.
    func testAViewThatIsCollapsingIsCoveredWhereTheScreenShowsIt() throws {
        let screen = showScreen()
        let start = place(of: screen.secret)
        CatchDev.mask(screen.secret)

        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) {
            screen.secret.frame.size.height = 0
        }

        // Seconds into a minute: the screen shows the view a point or so shorter at most.
        try assertIsTheBlock(try screenshot(), over: start.insetBy(dx: 0, dy: 2), "the view, collapsing")
    }

    /// A stack view hides a view in an animation by shrinking it to nothing on the screen first. The view
    /// is hidden, and of no size, from the start.
    func testAViewThatAStackViewHidesInAnAnimationIsCoveredUntilItIsGone() throws {
        let host = whiteScreen()
        let secret = UIView(), below = UIView()
        secret.backgroundColor = .red
        below.backgroundColor = .blue
        let stack = UIStackView(arrangedSubviews: [secret, below])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(stack)
        let height = secret.heightAnchor.constraint(equalToConstant: 120)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: host.view.topAnchor, constant: 200),
            stack.leadingAnchor.constraint(equalTo: host.view.leadingAnchor, constant: 40),
            stack.widthAnchor.constraint(equalToConstant: 120),
            height,
            below.heightAnchor.constraint(equalToConstant: 60),
        ])
        show(host)
        let start = place(of: secret)
        CatchDev.mask(secret)

        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) {
            secret.isHidden = true
            stack.layoutIfNeeded()
        }

        XCTAssertTrue(secret.isHidden, "precondition: hidden from the start")
        try assertIsTheBlock(try screenshot(), over: start.insetBy(dx: 0, dy: 2), "the view, on its way out")
    }

    /// What a masked view's subviews draw outside it is covered where the screen shows it as well: a
    /// subview on its way in from outside the view, and one fading out there.
    func testASubviewThatMovesOrFadesOutsideTheMaskedViewIsCovered() throws {
        let screen = showScreen()
        let tail = UIView(frame: CGRect(x: 150, y: 0, width: 60, height: 60))
        tail.backgroundColor = .green
        screen.secret.addSubview(tail)
        let outside = place(of: tail)
        CatchDev.mask(screen.secret)

        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) { tail.frame.origin.x = 0 }
        try assertIsTheBlock(try screenshot(), over: outside.insetBy(dx: 2, dy: 0), "a subview on its way in")

        tail.layer.removeAllAnimations()
        tail.frame.origin.x = 150
        UIView.animate(withDuration: 60, delay: 0, options: .curveLinear) { tail.alpha = 0 }
        try assertIsTheBlock(try screenshot(), over: outside, "a subview fading out")
    }

    /// What a view draws outside its bounds when it doesn't clip to them: a picture larger than its image
    /// view, the path of a shape layer, and a shadow. Each is red, on a white screen.
    func testWhatAViewDrawsOutsideItsBoundsIsCovered() throws {
        let host = whiteScreen()
        // A picture of 200 by 200 points at its own size, in an image view of 60 by 60.
        let centred = UIImageView(frame: CGRect(x: 100, y: 100, width: 60, height: 60))
        centred.contentMode = .center
        centred.image = solid(.red, CGSize(width: 200, height: 200))
        // A picture of 4 by 1, scaled to fill an image view of 60 by 60.
        let filled = UIImageView(frame: CGRect(x: 150, y: 340, width: 60, height: 60))
        filled.contentMode = .scaleAspectFill
        filled.image = solid(.red, CGSize(width: 240, height: 60))
        // A shape layer of no size, whose path is drawn to the right of the view, in a view of 40 by 40.
        let drawing = UIView(frame: CGRect(x: 40, y: 440, width: 40, height: 40))
        let shape = CAShapeLayer()
        shape.path = UIBezierPath(rect: CGRect(x: 0, y: 0, width: 240, height: 30)).cgPath
        shape.fillColor = UIColor.red.cgColor
        drawing.layer.addSublayer(shape)
        // A label whose layer casts a hard shadow, a sharp copy of its words, 50 points below it.
        let label = UILabel(frame: CGRect(x: 40, y: 520, width: 300, height: 40))
        label.text = "CF 0473 8812"
        label.font = .systemFont(ofSize: 30, weight: .bold)
        label.layer.shadowColor = UIColor.red.cgColor
        label.layer.shadowOpacity = 1
        label.layer.shadowRadius = 0
        label.layer.shadowOffset = CGSize(width: 0, height: 50)
        let views = [centred, filled, drawing, label]
        for view in views { host.view.addSubview(view) }
        show(host)
        // Where each draws, and a part of that outside the view.
        let drawn = [
            ("the picture at its own size", CGRect(x: 20, y: 20, width: 220, height: 220), CGRect(x: 40, y: 40, width: 180, height: 50)),
            ("the picture scaled to fill", CGRect(x: 50, y: 330, width: 260, height: 80), CGRect(x: 70, y: 350, width: 70, height: 40)),
            ("the path", CGRect(x: 30, y: 430, width: 270, height: 60), CGRect(x: 90, y: 445, width: 180, height: 20)),
            ("the shadow", CGRect(x: 30, y: 510, width: 320, height: 110), CGRect(x: 40, y: 565, width: 300, height: 50)),
        ]
        let unmasked = try screenshot()
        for (what, _, outside) in drawn {
            XCTAssertGreaterThan(try count(in: unmasked, over: outside, where: isRed), 0, "precondition: \(what), outside the view")
        }

        for view in views { CatchDev.mask(view) }
        let shot = try screenshot()

        for (what, all, _) in drawn {
            XCTAssertEqual(try count(in: shot, over: all, where: isRed), 0, what)
        }
    }

    /// A window can be masked too: then all of it is.
    func testAMaskedWindowIsCoveredWhole() throws {
        _ = showScreen()
        let window = try XCTUnwrap(self.window)

        CatchDev.mask(window)

        try assertIsTheBlock(try screenshot(), over: window.bounds, "the window")
    }

    /// A navigation transition moves the screens across the window. The frames of their views are where
    /// they end up from the start, and the screen shows them on their way. Screenshots are taken all
    /// through a push and a pop.
    func testAViewOnAScreenThatIsPushedOrPoppedIsCoveredOnItsWay() throws {
        let navigation = UINavigationController(rootViewController: whiteScreen())
        show(navigation)
        let pushed = whiteScreen()
        let secret = UIView(frame: CGRect(x: 20, y: 200, width: 300, height: 200))
        secret.backgroundColor = .red
        pushed.view.addSubview(secret)
        CatchDev.mask(secret)

        let band = CGRect(x: 0, y: 190, width: 10000, height: 220)
        // A slow machine fits few screenshots into one transition. The push and the pop are done
        // again, five times at most, until each has had three or more in one go. Every screenshot
        // of every try is held to the same: no red.
        var mostWhilePushed = 0, mostWhilePopped = 0
        for attempt in 1...5 where mostWhilePushed < 3 || mostWhilePopped < 3 {
            navigation.pushViewController(pushed, animated: true)
            // The screen can show a view in a push a frame behind where its layers say, and at the end of
            // the push, a frame behind where it stops: the block is a few points larger all the way.
            spin(until: { secret.window != nil })
            XCTAssertNotNil(navigation.transitionCoordinator, "precondition: the push has begun and not ended, try \(attempt)")
            try assertIsTheBlock(
                try XCTUnwrap(CatchDevReporterTesting.captureScreen()), over: CGRect(x: 17, y: 200, width: 3, height: 200),
                "a few points before where it stops, try \(attempt)"
            )
            let pushing = try redInScreenshots(over: band, while: { navigation.transitionCoordinator != nil })
            XCTAssertEqual(
                pushing.filter { $0 > 0 }, [],
                "red pixels in screenshots taken while the screen was pushed, try \(attempt): \(pushing)"
            )
            mostWhilePushed = max(mostWhilePushed, pushing.count)

            navigation.popViewController(animated: true)
            let popping = try redInScreenshots(over: band, while: { navigation.transitionCoordinator != nil })
            XCTAssertEqual(
                popping.filter { $0 > 0 }, [],
                "red pixels in screenshots taken while the screen was popped, try \(attempt): \(popping)"
            )
            mostWhilePopped = max(mostWhilePopped, popping.count)
            spin(until: { secret.window == nil && navigation.transitionCoordinator == nil })
        }
        try XCTSkipIf(
            mostWhilePushed < 3 || mostWhilePopped < 3,
            "precondition: in five tries, no more than \(mostWhilePushed) screenshots were taken while the screen was pushed "
                + "and \(mostWhilePopped) while it was popped; three of each are needed"
        )
    }

    /// The reporter is asked for while a screen is on its way in a push and in a pop, eight times, a little
    /// later each round. Its screenshot is taken once the screen has stopped, or a second later.
    func testAViewOnAScreenIsCoveredWhenTheReporterIsAskedForWhileItIsPushedOrPopped() throws {
        let navigation = UINavigationController(rootViewController: whiteScreen())
        show(navigation)
        let pushed = whiteScreen()
        let secret = UIView(frame: CGRect(x: 20, y: 200, width: 300, height: 200))
        secret.backgroundColor = .red
        pushed.view.addSubview(secret)
        CatchDev.mask(secret)
        let moving = { navigation.transitionCoordinator != nil }

        for round in 1...8 {
            let moves = [
                ("pushed", { navigation.pushViewController(pushed, animated: true) }),
                ("popped", { _ = navigation.popViewController(animated: true) }),
            ]
            for (way, move) in moves {
                move()
                spin(until: { secret.window != nil && moving() })
                spin(until: { false }, timeout: Double(round - 1) * 0.03)
                let wasMoving = moving()

                let shot = try reporterShot()

                XCTAssertEqual(
                    try count(in: shot, where: isRed), 0,
                    "red pixels: asked for while the screen was \(way), round \(round), still on its way: \(wasMoving)"
                )
                spin(until: { !moving() })
            }
        }
    }

    /// A sheet slides up over the screen, and down again, eight times, and the reporter is asked for on
    /// its way each time, a little later each round. The screen can show a view on a sheet some frames
    /// behind where its layers say: on iOS 15.5 in CI (Dec 11, 2026), screenshots taken on the way
    /// showed a strip of the view in 5 of 16 moves, half of the view in one. The reporter's screenshot
    /// waits until the masked views have stopped (`ScreenshotCapturer.stillFor`), and none shows it.
    func testAViewOnASheetIsCoveredWhenTheReporterIsAskedForOnItsWayUpAndDown() throws {
        let host = whiteScreen()
        show(host)
        let sheet = whiteScreen()
        let secret = UIView(frame: CGRect(x: 20, y: 200, width: 300, height: 200))
        secret.backgroundColor = .red
        sheet.view.addSubview(secret)
        CatchDev.mask(secret)
        let moving = { host.transitionCoordinator != nil || sheet.transitionCoordinator != nil }
        // The screen shows the view away from where its frame puts it: on its way, at neither end.
        let onItsWay = {
            guard let shown = self.shownPlace(of: secret) else { return false }
            return abs(shown.minY - self.place(of: secret).minY) > 1
        }

        for round in 1...8 {
            for (way, move) in [("up", { host.present(sheet, animated: true) }), ("down", { sheet.dismiss(animated: true) })] {
                move()
                spin(until: onItsWay)
                spin(until: { false }, timeout: Double(round - 1) * 0.02)
                XCTAssertTrue(moving() && onItsWay(), "precondition: the sheet is on its way \(way) as the reporter is asked for, round \(round)")

                let shot = try reporterShot()

                XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels: asked for on the way \(way), round \(round)")
                spin(until: { !moving() })
            }
        }
    }

    /// The window takes a frame of the screen or a few to draw, and what moves goes on moving meanwhile. A
    /// view that crosses the screen in a fraction of a second, 2 points a millisecond, is covered wherever
    /// the drawing caught it. Screenshots are taken as often as the reporter could be opened.
    func testAViewThatMovesFastIsCoveredWhereverTheDrawingCatchesIt() throws {
        let host = whiteScreen()
        let secret = UIView(frame: CGRect(x: 0, y: 300, width: 100, height: 100))
        secret.backgroundColor = .red
        host.view.addSubview(secret)
        show(host)
        CatchDev.mask(secret)
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = 50
        move.toValue = 350
        move.duration = 0.15
        move.autoreverses = true
        move.repeatCount = .infinity
        secret.layer.add(move, forKey: "move")
        spin(until: { false }, timeout: 0.2)

        var shots: [[UInt8]] = []
        for _ in 0..<40 {
            shots.append(try bytes(of: try XCTUnwrap(CatchDevReporterTesting.captureScreen()), over: place(of: secret).insetBy(dx: -1000, dy: -10)))
            spin(until: { false }, timeout: 0.023)
        }

        let leaks = shots.map { count($0, where: isRed) }
        XCTAssertEqual(leaks.filter { $0 > 0 }, [], "red pixels in 40 screenshots: \(leaks)")
    }

    /// Where an animation has taken a view, its layers say once in a transaction: asked again later in it,
    /// they give the same answer, however far the view has gone since. Here the app asks where a moving
    /// view is, as layout code does, and works for a tenth of a second, and then the screenshot is taken,
    /// all in one turn of the run loop: the screen has moved the view 30 points meanwhile. The capture
    /// ends the transaction before it looks (`CATransaction.flush()`). Without that, the block is where
    /// the view was when the app asked, and a strip of the view shows ahead of it.
    func testAMovingViewIsCoveredWhereTheScreenShowsItAfterTheAppAskedWhereItWas() throws {
        let host = whiteScreen()
        let secret = UIView(frame: CGRect(x: 0, y: 300, width: 100, height: 100))
        secret.backgroundColor = .red
        host.view.addSubview(secret)
        show(host)
        CatchDev.mask(secret)
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = 50
        move.toValue = 350
        move.duration = 1
        secret.layer.add(move, forKey: "move")
        CATransaction.flush()
        spin(until: { false }, timeout: 0.1)

        _ = secret.layer.presentation() // the app asks where the view is
        let asked = CACurrentMediaTime()
        while CACurrentMediaTime() - asked < 0.1 {} // and works for a tenth of a second
        let shot = try XCTUnwrap(CatchDevReporterTesting.captureScreen())

        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels: the block is where the view was a tenth of a second before")
    }

    /// `mask` and `unmask` are for the main thread, as everything with a view is, and work from any
    /// other at once all the same.
    func testMaskAndUnmaskWorkFromAnyThread() throws {
        let screen = showScreen()
        let secret = screen.secret

        DispatchQueue.global().sync { CatchDev.mask(secret) }
        try assertIsTheBlock(try screenshot(), over: place(of: secret), "masked on another thread")
        DispatchQueue.global().sync { CatchDev.unmask(secret) }
        try assertIs(try screenshot(), red, over: place(of: secret), "unmasked on another thread")

        // Eight threads at once, while screenshots are taken on this one.
        let views = (0..<64).map { _ in UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)) }
        for view in views { screen.box.addSubview(view) }
        let threads = DispatchGroup()
        threads.enter()
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: 8) { thread in
                for _ in 0..<4000 {
                    for view in views[thread * 8..<thread * 8 + 8] {
                        CatchDev.mask(view)
                        CatchDev.unmask(view)
                    }
                }
            }
            threads.leave()
        }
        var screenshots = 0
        while threads.wait(timeout: .now()) == .timedOut {
            _ = CatchDevReporterTesting.captureScreen()
            screenshots += 1
        }
        XCTAssertGreaterThan(screenshots, 0, "precondition: screenshots taken meanwhile")
        CatchDev.mask(secret)
        try assertIsTheBlock(try screenshot(), over: place(of: secret), "masked after all that")
    }

    // MARK: - As the reporter opens

    /// An animation moves a masked view as the reporter is asked for. The screen can show the view some
    /// frames behind where its layers say, so the reporter takes its screenshot once the view has
    /// stopped and stayed where it is for a while (`ScreenshotCapturer.stillFor`). The block is where
    /// it stopped, and nothing of it is left where it began.
    func testTheReporterTakesItsScreenshotOnceAMovingMaskedViewHasStopped() throws {
        let screen = showScreen()
        let start = place(of: screen.secret)
        CatchDev.mask(screen.secret)
        try ownTheKeyWindow() // before the view moves: the wait is for this window's views
        var stopped: CFTimeInterval?
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveLinear) {
            screen.secret.frame.origin.x += 140
        } completion: { _ in
            stopped = CACurrentMediaTime()
        }

        let shot = try reporterShot()
        let taken = CACurrentMediaTime()

        // Whenever it was taken, nothing of the view is in it, and the block is where it stopped.
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels")
        try assertIsTheBlock(shot, over: place(of: screen.secret), "where it stopped")
        if let stopped, taken > stopped {
            try assertIs(shot, white, over: start.insetBy(dx: 0, dy: 2), "where it began")
        } else {
            // On a machine under load the screen's first frames can come before it shows the view
            // moving at all (iOS 15.5 in CI, twice in five runs). The reporter has then seen nothing
            // move and takes its screenshot, with the block over the view's whole way: from where
            // the screen still shows it to where its frame already puts it.
            try assertIsTheBlock(shot, over: start, "where it began, taken before the view stopped")
        }
    }

    /// An animation that the app has started has not always begun to move its view: it has a delay, or
    /// the system is slow to start it, as on a loaded machine (iOS 15.5 in CI, Dec 12 and 13, 2026:
    /// the screenshot was taken two frames in, before the view had moved). The view's frame is where
    /// it will stop and the screen shows it where it began, so it is on its way, and the reporter
    /// waits for it as for a view that moves.
    func testTheReporterWaitsForAMaskedViewWhoseAnimationHasNotBegunToMoveIt() throws {
        var animators: [UIViewPropertyAnimator] = []
        // Each starts an animation that moves the view 140 points along, and returns how long it is
        // until the view has stopped.
        let kinds: [(String, (UIView) -> TimeInterval)] = [
            ("a delay of 0.1", { secret in
                UIView.animate(withDuration: 0.2, delay: 0.1, options: .curveLinear) { secret.frame.origin.x += 140 }
                return 0.3
            }),
            ("a delay of 0.5", { secret in
                UIView.animate(withDuration: 0.2, delay: 0.5, options: .curveLinear) { secret.frame.origin.x += 140 }
                return 0.7
            }),
            ("a spring with a delay", { secret in
                UIView.animate(withDuration: 0.3, delay: 0.3, usingSpringWithDamping: 1, initialSpringVelocity: 0) {
                    secret.frame.origin.x += 140
                }
                return 0.6
            }),
            ("a property animator started after a delay", { secret in
                let animator = UIViewPropertyAnimator(duration: 0.2, curve: .easeIn) { secret.frame.origin.x += 140 }
                animator.startAnimation(afterDelay: 0.4)
                animators.append(animator)
                return 0.6
            }),
            ("an animation of the layer that begins later", { secret in
                let move = CABasicAnimation(keyPath: "position.x")
                move.fromValue = secret.layer.position.x
                move.toValue = secret.layer.position.x + 140
                move.beginTime = secret.layer.convertTime(CACurrentMediaTime(), from: nil) + 0.4
                move.duration = 0.2
                move.fillMode = .backwards
                secret.layer.add(move, forKey: "late")
                secret.layer.position.x += 140
                return 0.6
            }),
        ]
        for (kind, start) in kinds {
            let screen = showScreen()
            let from = place(of: screen.secret)
            CatchDev.mask(screen.secret)
            let began = CACurrentMediaTime()
            let stops = began + start(screen.secret)

            let shot = try reporterShot()
            let taken = CACurrentMediaTime()

            XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels, \(kind)")
            XCTAssertGreaterThan(taken, stops, "the screenshot was taken before the view had stopped, \(kind)")
            try assertIsTheBlock(shot, over: from.offsetBy(dx: 140, dy: 0), "where it stopped, \(kind)")
            try assertIs(shot, white, over: from.insetBy(dx: 0, dy: 2), "where it began, \(kind)")
            CatchDev.unmask(screen.secret)
            window?.isHidden = true
        }
    }

    /// An animation can leave a view away from its frame for good: it has ended and is kept, on the
    /// view or on a view around it, or its time is stopped. Such a view is at rest. The reporter does
    /// not wait for it, and the block covers it where the screen shows it and where its frame puts it.
    func testAViewThatAnAnimationHasLeftAwayFromItsFrameIsNotWaitedFor() throws {
        var animators: [UIViewPropertyAnimator] = []
        let kinds: [(String, (UIView, UIView) -> Void)] = [
            ("an animation that ended and is kept", { secret, _ in
                let move = CABasicAnimation(keyPath: "position.x")
                move.byValue = 100
                move.duration = 0.05
                move.fillMode = .forwards
                move.isRemovedOnCompletion = false
                secret.layer.add(move, forKey: "kept")
            }),
            ("an animation of the view around it that ended and is kept", { _, box in
                let shrink = CABasicAnimation(keyPath: "transform.scale")
                shrink.toValue = 0.5
                shrink.duration = 0.05
                shrink.fillMode = .forwards
                shrink.isRemovedOnCompletion = false
                box.layer.add(shrink, forKey: "kept")
            }),
            ("an animation that repeated twice, there and back, and is kept", { secret, _ in
                let move = CABasicAnimation(keyPath: "position.y")
                move.byValue = 60
                move.duration = 0.03
                move.autoreverses = true
                move.repeatCount = 2
                move.fillMode = .forwards
                move.isRemovedOnCompletion = false
                secret.layer.add(move, forKey: "kept")
                let stay = CABasicAnimation(keyPath: "position.x")
                stay.byValue = 100
                stay.duration = 0.03
                stay.fillMode = .forwards
                stay.isRemovedOnCompletion = false
                secret.layer.add(stay, forKey: "kept too")
            }),
            ("an animation stopped on its way, with the layer's speed 0", { secret, _ in
                UIView.animate(withDuration: 5, delay: 0, options: .curveLinear) { secret.frame.origin.x += 140 }
                secret.layer.timeOffset = secret.layer.convertTime(CACurrentMediaTime(), from: nil) + 1
                secret.layer.speed = 0
            }),
            ("an animation stopped on its way, with the speed 0 on the view around it", { secret, box in
                UIView.animate(withDuration: 5, delay: 0, options: .curveLinear) { secret.frame.origin.x += 140 }
                box.layer.timeOffset = box.layer.convertTime(CACurrentMediaTime(), from: nil) + 1
                box.layer.speed = 0
            }),
            ("a property animator paused half-way", { secret, _ in
                let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) { secret.frame.origin.x += 140 }
                animator.pausesOnCompletion = true
                animator.fractionComplete = 0.5
                animators.append(animator)
            }),
        ]
        for (kind, leave) in kinds {
            let screen = showScreen()
            CatchDev.mask(screen.secret)
            leave(screen.secret, screen.box)
            spin(until: { false }, timeout: 0.4)
            let frame = place(of: screen.secret)
            let shown = try XCTUnwrap(shownPlace(of: screen.secret), kind)
            XCTAssertGreaterThan(
                max(abs(shown.minX - frame.minX), abs(shown.width - frame.width)), 20,
                "precondition: the screen shows the view away from its frame, \(kind)"
            )

            let began = CACurrentMediaTime()
            let shot = try reporterShot()
            let waited = CACurrentMediaTime() - began

            XCTAssertLessThan(waited, 0.25, "the reporter waited for a view at rest, \(kind)")
            XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels, \(kind)")
            animators.forEach { $0.stopAnimation(true) }
            animators = []
            CatchDev.unmask(screen.secret)
            window?.isHidden = true
        }
    }

    /// A property animator that is paused has left its view at rest, and the reporter takes its
    /// screenshot at once. Continued, it moves the view again, and the reporter waits for it to stop.
    func testAPausedAnimatorIsNotWaitedForUntilItIsContinued() throws {
        let screen = showScreen()
        let from = place(of: screen.secret)
        CatchDev.mask(screen.secret)
        var stopped: CFTimeInterval?
        let animator = UIViewPropertyAnimator(duration: 0.6, curve: .linear) { screen.secret.frame.origin.x += 140 }
        animator.addCompletion { _ in stopped = CACurrentMediaTime() }
        animator.fractionComplete = 0.5
        spin(until: { false }, timeout: 0.3)

        var began = CACurrentMediaTime()
        var shot = try reporterShot()
        XCTAssertLessThan(CACurrentMediaTime() - began, 0.25, "paused: the reporter waited")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels, paused")
        XCTAssertNil(stopped, "precondition: it has not run to its end")

        animator.startAnimation()
        began = CACurrentMediaTime()
        shot = try reporterShot()
        let taken = CACurrentMediaTime()
        XCTAssertGreaterThan(taken, stopped ?? .infinity, "continued: the screenshot was taken before the view had stopped")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels, continued")
        try assertIsTheBlock(shot, over: from.offsetBy(dx: 140, dy: 0), "where it stopped")
        try assertIs(shot, white, over: from.insetBy(dx: 0, dy: 2), "where it began")
    }

    /// Core Animation writes into an animation when it begins only once it has taken it on, at the end
    /// of the turn that added it. Until then an animation with a delay reads as one that began long
    /// ago, and a kept one as ended. The reporter believes a kept animation's time once it has read
    /// the same in two frames: here one is started in the very frame the screenshot was to be taken in.
    func testAKeptAnimationStartedInTheFrameOfTheScreenshotIsWaitedFor() throws {
        final class InFrame: NSObject {
            var frames = 0
            var inSecond: (() -> Void)?
            @objc func frame(_ link: CADisplayLink) {
                frames += 1
                guard frames == 2 else { return }
                link.invalidate()
                inSecond?()
            }
        }
        let screen = showScreen()
        let from = place(of: screen.secret)
        CatchDev.mask(screen.secret)
        var stopped: CFTimeInterval?
        var animator: UIViewPropertyAnimator?
        let starter = InFrame()
        starter.inSecond = {
            let moving = UIViewPropertyAnimator(duration: 0.2, curve: .linear) { screen.secret.frame.origin.x += 140 }
            moving.addCompletion { _ in stopped = CACurrentMediaTime() }
            moving.startAnimation(afterDelay: 0.3)
            animator = moving
        }
        // Added before the reporter's own, so that it is called first in each frame.
        let link = CADisplayLink(target: starter, selector: #selector(InFrame.frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)

        let shot = try reporterShot()
        let taken = CACurrentMediaTime()

        XCTAssertNotNil(animator, "precondition: the animation was started as the reporter waited")
        XCTAssertGreaterThan(taken, stopped ?? .infinity, "the screenshot was taken before the view had stopped")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels")
        try assertIsTheBlock(shot, over: from.offsetBy(dx: 140, dy: 0), "where it stopped")
    }

    /// A view that is added and masked in the turn that asks for the reporter has never been on the
    /// screen: it is on its way from nowhere, and is not waited for.
    func testAViewAddedAndMaskedAsTheReporterIsAskedForIsNotWaitedFor() throws {
        let screen = showScreen()
        screen.secret.backgroundColor = .white
        spin(until: { false }, timeout: 0.4)
        let secret = UIView(frame: CGRect(x: 150, y: 20, width: 100, height: 60))
        secret.backgroundColor = .red
        screen.box.addSubview(secret)
        CatchDev.mask(secret)

        let began = CACurrentMediaTime()
        let shot = try reporterShot()

        XCTAssertLessThan(CACurrentMediaTime() - began, 0.25, "the reporter waited for a view that only came")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels")
        try assertIsTheBlock(shot, over: place(of: secret), "the view that came")
    }

    /// Masked views that are at rest are not waited for: the screenshot is taken a few frames after the
    /// reporter is asked for, in UIKit and in SwiftUI, also where a block reaches under the bars.
    func testTheReporterDoesNotWaitForMaskedViewsAtRest() throws {
        // As long as the reporter waits for a view that has moved to stay where it is.
        let stillFor = 0.25
        let screen = showScreen()
        CatchDev.mask(screen.secret)
        spin(until: { false }, timeout: 0.5)
        var began = CACurrentMediaTime()
        _ = try reporterShot()
        XCTAssertLessThan(CACurrentMediaTime() - began, stillFor, "a UIKit view at rest")
        CatchDev.unmask(screen.secret)
        window?.isHidden = true

        // A window that is masked is covered whole: it is nowhere to be on its way to.
        _ = showScreen()
        let whole = try XCTUnwrap(window)
        CatchDev.mask(whole)
        spin(until: { false }, timeout: 0.5)
        began = CACurrentMediaTime()
        _ = try reporterShot()
        XCTAssertLessThan(CACurrentMediaTime() - began, stillFor, "a masked window")
        CatchDev.unmask(whole)
        whole.isHidden = true

        showSwiftUI(Squares(model: MaskModel(masked: true)))
        spin(until: { false }, timeout: 0.5)
        began = CACurrentMediaTime()
        _ = try reporterShot()
        XCTAssertLessThan(CACurrentMediaTime() - began, stillFor, "a SwiftUI view at rest")
        window?.isHidden = true

        for layout in Rows.Layout.allCases {
            show(UIHostingController(rootView: Rows(layout: layout)))
            spin(until: { false }, timeout: 0.5)
            began = CACurrentMediaTime()
            _ = try reporterShot()
            XCTAssertLessThan(CACurrentMediaTime() - began, stillFor, "rows in SwiftUI at rest, \(layout)")
            window?.isHidden = true
        }
    }

    /// The work of the turn that asks for the reporter can keep the main thread busy, as laying out a
    /// screen that is pushed does on an older phone, and that work often starts a view moving. The screen
    /// shows no frame meanwhile, and the reporter waits for its frames all the same, then for the view to
    /// stop. In the first version of the wait, a fifth of a second without frames took the screenshot at
    /// once, as in the background, with the view on its way.
    func testTheReporterWaitsForAMovingMaskedViewWhenTheMainThreadWasBusy() throws {
        let screen = showScreen()
        CatchDev.mask(screen.secret)
        try ownTheKeyWindow() // before the view moves: the wait is for this window's views
        var stopped: CFTimeInterval?
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveLinear) {
            screen.secret.frame.origin.x += 140
        } completion: { _ in
            stopped = CACurrentMediaTime()
        }

        var shot: UIImage??
        try ownTheKeyWindow()
        CatchDevReporterTesting.captureScreenOnceShown { shot = .some($0) }
        // A quarter of a second of the app's own work, right after the reporter's.
        DispatchQueue.main.async { Thread.sleep(forTimeInterval: 0.25) }
        spin(until: { shot != nil })
        let taken = CACurrentMediaTime()

        XCTAssertGreaterThan(taken, try XCTUnwrap(stopped, "the animation ended"), "the screenshot was taken before the view stopped")
        let image = try XCTUnwrap(shot ?? nil, "the screen couldn't be captured")
        try assertIsTheBlock(image, over: place(of: screen.secret), "where it stopped")
        XCTAssertEqual(try count(in: image, where: isRed), 0, "red pixels")
    }

    /// A view the app moves itself in every frame, with no animation, as a scroll view moves its rows, is
    /// still moving a second after the reporter was asked for. The reporter takes its screenshot then
    /// (`ScreenshotCapturer.waitAtMost`), and the block covers where the view was in the quarter of a
    /// second before, as well as where it is: the screen can show it where it was. The view goes 200
    /// points a second, one way, so where it was is a strip of the screen that it has left.
    func testAViewStillMovingAfterASecondIsCoveredWhereItWasInTheLastQuarterSecond() throws {
        let host = whiteScreen()
        let secret = UIView(frame: CGRect(x: 0, y: 300, width: 100, height: 100))
        secret.backgroundColor = .red
        host.view.addSubview(secret)
        show(host)
        CatchDev.mask(secret)
        let mover = EveryFrame(moving: secret, at: 200, across: 0...300)
        defer { mover.stop() }
        spin(until: { false }, timeout: 0.1)

        let asked = CACurrentMediaTime()
        let shot = try reporterShot()
        let taken = CACurrentMediaTime()

        XCTAssertGreaterThan(taken - asked, 0.9, "the screenshot waited a second for the view to stop")
        XCTAssertLessThan(mover.x(at: taken), 300, "precondition: the view was still moving")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels")
        // Where the view's left edge was from a tenth to a twentieth of a second before the reporter
        // stopped waiting, a second after it was asked for: behind where the view is as the screenshot is
        // taken, and further than a frame's way. Counted from then, not from when the screenshot came back,
        // which takes as long as the drawing does.
        let due = asked + 1
        let left = mover.x(at: due - 0.1), right = mover.x(at: due - 0.05)
        try assertIsTheBlock(shot, over: CGRect(x: left + 1, y: 305, width: right - left - 2, height: 90), "where it was")
    }

    /// The app hides, removes or moves a masked view just as it opens the reporter, in the same turn of
    /// the main queue as the reporter's own work: a button's action that closes a panel and opens the
    /// reporter, say. The screen shows that change a frame later. Until Dec 2026 the screenshot was taken
    /// straight away, and in about 1 screenshot in 5 it showed the view, where its block no longer was.
    /// Now the reporter takes it once the screen has shown two more frames. Each change 5 times, a few
    /// milliseconds apart in the frame.
    func testAViewTheAppHidesRemovesOrMovesAsItOpensTheReporterIsNotInItsScreenshot() throws {
        let host = whiteScreen()
        let box = UIView(frame: host.view.bounds) // a view the app removes, with the masked view in it
        let secret = UIView(frame: CGRect(x: 40, y: 200, width: 120, height: 60))
        secret.backgroundColor = .red
        CatchDev.mask(secret)
        show(host)
        let changes: [(name: String, make: () -> Void)] = [
            ("hidden", { secret.isHidden = true }),
            ("removed", { secret.removeFromSuperview() }),
            ("moved", { secret.frame.origin.x += 200 }),
            ("its superview removed", { box.removeFromSuperview() }),
        ]

        var leaks: [String] = []
        for i in 0..<20 {
            let change = changes[i % changes.count]
            host.view.addSubview(box)
            box.addSubview(secret)
            secret.isHidden = false
            secret.frame.origin.x = 40
            window?.layoutIfNeeded()
            CATransaction.flush()
            spin(until: { false }, timeout: 0.12 + Double(i % 3) * 0.01)

            DispatchQueue.main.async(execute: change.make)
            CatchDev.presentReporter()
            if try count(in: try reporterScreenshot(over: host), where: isRed) > 0 { leaks.append(change.name) }

            host.dismiss(animated: false)
            spin(until: { host.presentedViewController == nil })
        }

        XCTAssertEqual(leaks, [], "the view showed in the reporter's screenshot")
    }

    // MARK: - SwiftUI

    func testCatchdevMaskCoversItsViewAndNotTheViewUnderIt() throws {
        let squares = showSwiftUI(masked: nil) // `catchdevMask()`

        let shot = try screenshot()

        try assertIsTheBlock(shot, over: squares.secret, "the masked view")
        try assertIs(shot, blue, over: squares.neighbour, "the view under it")
        try assertIs(shot, white, over: squares.secret.offsetBy(dx: 120, dy: 0), "the screen beside it")
    }

    func testCatchdevMaskOfFalseLeavesTheViewInTheScreenshot() throws {
        let model = MaskModel(masked: false)
        let squares = showSwiftUI(Squares(model: model))
        try assertIs(try screenshot(), red, over: squares.secret, "catchdevMask(false)")

        model.masked = true
        try assertIsTheBlock(try screenshot(), over: squares.secret, "catchdevMask(true)")

        model.masked = false
        try assertIs(try screenshot(), red, over: squares.secret, "catchdevMask(false) again")
    }

    /// `offset` moves what is drawn and leaves the frame where it is. Written after `catchdevMask()`, as
    /// the README says to, it moves the block with the view.
    func testCatchdevMaskBeforeAnOffsetCoversTheViewWhereItIsDrawn() throws {
        let squares = showSwiftUI(Moved())

        let shot = try screenshot()

        try assertIsTheBlock(shot, over: squares.secret.offsetBy(dx: 120, dy: 0), "the view, moved")
        try assertIs(shot, white, over: squares.secret, "its frame, where nothing is drawn now")
    }

    /// SwiftUI moves a view in an animation as it chooses: by the frame it gives each view in every frame
    /// of the screen, or by the view's layers. With `catchdevMask()` before the `offset`, the block moves
    /// with the view, and the reporter, asked for while the view is on its way, waits until it has
    /// stopped.
    func testCatchdevMaskOnAViewSwiftUIMovesInAnAnimationCoversItWhereItStops() throws {
        let model = SlideModel()
        let squares = showSwiftUI(Sliding(model: model))
        withAnimation(.linear(duration: 0.5)) { model.offset = 120 }
        spin(until: { false }, timeout: 0.1)

        let shot = try reporterShot()

        try assertIsTheBlock(shot, over: squares.secret.offsetBy(dx: 120, dy: 0), "the view, where it stopped")
        XCTAssertEqual(try count(in: shot, where: isRed), 0, "red pixels")
    }

    /// SwiftUI draws a `drawingGroup()` as one image, with no views in it, so a `catchdevMask()` inside
    /// one finds nothing to cover. On the group, as the README says, it covers the group.
    func testCatchdevMaskOnADrawingGroupCoversTheGroup() throws {
        let squares = showSwiftUI(Grouped())

        let shot = try screenshot()

        try assertIsTheBlock(shot, over: squares.secret, "the group")
        try assertIs(shot, blue, over: squares.neighbour, "the view under it")
    }

    /// A `List` or a `ScrollView` is laid out inside the safe area, and draws its rows under the bars as
    /// well: the status bar, the navigation bar, the tab bar and the home indicator. Masked, as in the
    /// README, its block goes on to the window's edges there, with the list at rest and scrolled.
    func testCatchdevMaskOnAListOrAScrollViewCoversItsRowsUnderTheBars() throws {
        for layout in Rows.Layout.allCases {
            show(UIHostingController(rootView: Rows(layout: layout)))
            let root = try XCTUnwrap(window)
            let rows = try XCTUnwrap(
                scrollViews(in: root).max { $0.contentSize.height < $1.contentSize.height }, "\(layout): no scroll view"
            )
            XCTAssertGreaterThan(rows.contentSize.height, 2 * root.bounds.height, "precondition: \(layout) has rows to scroll")
            XCTAssertGreaterThan(root.safeAreaInsets.bottom, 0, "precondition: \(layout) has bars to draw under")

            XCTAssertEqual(try count(in: try screenshot(), where: isRed), 0, "red pixels, \(layout), at rest")
            rows.setContentOffset(CGPoint(x: 0, y: rows.contentOffset.y + 600), animated: false)
            XCTAssertEqual(try count(in: try screenshot(), where: isRed), 0, "red pixels, \(layout), scrolled")

            root.isHidden = true
        }
    }

    /// The modifier adds two UIKit views of no size, which change no layout and take no touch. Where
    /// SwiftUI draws by itself, in a picture an app makes of a view and in a `drawingGroup()`, it puts a
    /// yellow placeholder in the place of a UIKit view: of no size, there is none to see.
    @MainActor
    func testCatchdevMaskChangesNoLayoutNoPictureAndNoTouch() throws {
        let sizes = [false, true].map { masked in
            UIHostingController(rootView: Event(masked: masked)).sizeThatFits(in: CGSize(width: 320, height: 1000))
        }
        XCTAssertEqual(sizes[0], sizes[1], "the size it is laid out at")

        if #available(iOS 16, *) {
            for drawingGroup in [false, true] {
                let pictures = try [false, true].map { masked in
                    try XCTUnwrap(ImageRenderer(content: Event(masked: masked, drawingGroup: drawingGroup)).uiImage?.pngData())
                }
                XCTAssertEqual(pictures[0], pictures[1], "a picture of it, drawingGroup: \(drawingGroup)")
            }
        }

        // What a touch reaches, over the button and around it.
        let touched = try [false, true].map { masked in
            window?.isHidden = true
            showSwiftUI(Event(masked: masked))
            let root = try XCTUnwrap(window)
            return stride(from: 22.0, to: 180, by: 4).flatMap { x in
                stride(from: 102.0, to: 260, by: 4).map { y in
                    root.hitTest(CGPoint(x: x, y: y), with: nil).map { String(describing: type(of: $0)) }
                }
            }
        }
        XCTAssertGreaterThan(Set(touched[0]).count, 1, "precondition: a touch reaches the button and what is around it")
        XCTAssertEqual(touched[0], touched[1], "what a touch reaches")
    }

    // MARK: - The screen

    private let red: (Int, Int, Int) = (255, 0, 0)
    private let blue: (Int, Int, Int) = (0, 0, 255)
    private let white: (Int, Int, Int) = (255, 255, 255)

    /// A white screen in the key window with `box`, a view that draws nothing of its own, and in it
    /// `secret` (red) right over `neighbour` (blue).
    private func showScreen() -> (secret: UIView, neighbour: UIView, box: UIView) {
        let host = UIViewController()
        host.view.backgroundColor = .white
        let box = UIView(frame: CGRect(x: 20, y: 100, width: 280, height: 200))
        let secret = UIView(frame: CGRect(x: 20, y: 20, width: 120, height: 60))
        secret.backgroundColor = .red
        let neighbour = UIView(frame: CGRect(x: 20, y: 80, width: 120, height: 60))
        neighbour.backgroundColor = .blue
        box.addSubview(secret)
        box.addSubview(neighbour)
        host.view.addSubview(box)
        show(host)
        return (secret, neighbour, box)
    }

    /// The same screen in SwiftUI (`Squares`), in a hosting controller of 120 by 120 points on a white
    /// screen. Returns where its two views are laid out in the window.
    @discardableResult
    private func showSwiftUI<Content: View>(_ content: Content) -> (secret: CGRect, neighbour: CGRect) {
        let host = UIViewController()
        host.view.backgroundColor = .white
        let hosting = UIHostingController(rootView: content)
        hosting.view.backgroundColor = .white
        host.addChild(hosting)
        hosting.view.autoresizingMask = []
        hosting.view.frame = CGRect(x: 40, y: 120, width: 120, height: 120)
        host.view.addSubview(hosting.view)
        hosting.didMove(toParent: host)
        show(host)
        return (CGRect(x: 40, y: 120, width: 120, height: 60), CGRect(x: 40, y: 180, width: 120, height: 60))
    }

    private func showSwiftUI(masked: Bool?) -> (secret: CGRect, neighbour: CGRect) {
        showSwiftUI(Squares(model: MaskModel(masked: masked)))
    }

    private func show(_ root: UIViewController) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        waitUntilDrawn(window)
    }

    /// A screen that is white and holds nothing yet.
    private func whiteScreen() -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .white
        return host
    }

    /// A picture of one colour, `size` points large.
    private func solid(_ colour: UIColor, _ size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            colour.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        [view as? UIScrollView].compactMap { $0 } + view.subviews.flatMap(scrollViews(in:))
    }

    /// Screenshots taken one after another while `condition` holds, as fast as they come: the pixels of
    /// each in `rect`, counted afterwards. How many of them are red, in each.
    private func redInScreenshots(over rect: CGRect, while condition: () -> Bool) throws -> [Int] {
        var shots: [[UInt8]] = []
        while condition() {
            shots.append(try bytes(of: try XCTUnwrap(CatchDevReporterTesting.captureScreen()), over: rect))
            RunLoop.current.run(until: Date().addingTimeInterval(0.012))
        }
        return shots.map { count($0, where: isRed) }
    }

    /// Where `view` is in its window.
    private func place(of view: UIView) -> CGRect {
        view.convert(view.bounds, to: nil)
    }

    /// Where the screen shows `view` in its window, as its layers say: on its way, while an animation
    /// moves it. `nil` while it is in no window that the screen shows.
    private func shownPlace(of view: UIView) -> CGRect? {
        guard let window = view.window, let shown = view.layer.presentation(),
              let top = sequence(first: shown, next: \.superlayer).first(where: { $0.model() === window.layer })
        else { return nil }
        return shown.convert(shown.bounds, to: top)
    }

    /// The screenshot the reporter takes as it opens, asked for now (`captureScreenOnceShown`).
    private func reporterShot(file: StaticString = #filePath, line: UInt = #line) throws -> UIImage {
        var shot: UIImage??
        try ownTheKeyWindow(file: file, line: line)
        CatchDevReporterTesting.captureScreenOnceShown { shot = .some($0) }
        spin(until: { shot != nil })
        return try XCTUnwrap(shot ?? nil, "the screen couldn't be captured", file: file, line: line)
    }

    /// The reporter takes its screenshot of the key window, so a test that asks for one says so if its
    /// window isn't the key window, and makes it so.
    private func ownTheKeyWindow(file: StaticString = #filePath, line: UInt = #line) throws {
        let window = try XCTUnwrap(self.window, "no screen is showing", file: file, line: line)
        if !window.isKeyWindow { window.makeKey() }
        XCTAssertTrue(window.isKeyWindow, "precondition: the test's window is the key window", file: file, line: line)
    }

    /// The screenshot the reporter would take now, once the screen shows what the test changed.
    private func screenshot(file: StaticString = #filePath, line: UInt = #line) throws -> UIImage {
        window?.layoutIfNeeded()
        CATransaction.flush()
        spin(until: { false }, timeout: 0.2)
        return try XCTUnwrap(CatchDevReporterTesting.captureScreen(), "the screen couldn't be captured", file: file, line: line)
    }

    /// The screenshot in the reporter that `presentReporter()` opened over `host`.
    private func reporterScreenshot(over host: UIViewController, file: StaticString = #filePath, line: UInt = #line) throws -> UIImage {
        let card = { host.presentedViewController.flatMap { self.find(CatchDevReporterAccessibility.attachment(0), in: $0.view) } }
        spin(until: { card() != nil })
        let images = card()?.subviews.compactMap { ($0 as? UIImageView)?.image }
        return try XCTUnwrap(images?.first, "the reporter has no screenshot", file: file, line: line)
    }

    private func spin(until condition: () -> Bool, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for subview in view.subviews {
            if let hit = find(id, in: subview) { return hit }
        }
        return nil
    }

    // MARK: - Pixels

    /// The pixels of `image` inside `rect` (in the window's points), as sRGB bytes, RGBA.
    private func pixels(of image: UIImage, in rect: CGRect) throws -> [[UInt8]] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let scale = image.scale
        var out: [[UInt8]] = []
        for y in Int((rect.minY * scale).rounded(.up))..<min(height, Int((rect.maxY * scale).rounded(.down))) {
            for x in Int((rect.minX * scale).rounded(.up))..<min(width, Int((rect.maxX * scale).rounded(.down))) {
                let offset = (y * width + x) * 4
                out.append(Array(bytes[offset..<offset + 4]))
            }
        }
        return out
    }

    /// The pixels of `image` in `rect` (in the window's points, all of it when `nil`), as sRGB bytes,
    /// RGBA. Only that part of the image is drawn, so it is quick.
    private func bytes(of image: UIImage, over rect: CGRect? = nil) throws -> [UInt8] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let area = rect ?? CGRect(origin: .zero, size: image.size), scale = image.scale
        let x0 = max(0, Int((area.minX * scale).rounded(.up))), x1 = min(cgImage.width, Int((area.maxX * scale).rounded(.down)))
        let y0 = max(0, Int((area.minY * scale).rounded(.up))), y1 = min(cgImage.height, Int((area.maxY * scale).rounded(.down)))
        guard x1 > x0, y1 > y0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: (x1 - x0) * (y1 - y0) * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: x1 - x0, height: y1 - y0, bitsPerComponent: 8, bytesPerRow: (x1 - x0) * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Core Graphics counts from the bottom: this puts the image's pixel (x0, y0) top left.
        context.draw(cgImage, in: CGRect(x: -x0, y: y1 - cgImage.height, width: cgImage.width, height: cgImage.height))
        return bytes
    }

    /// How many of the pixels in `bytes` (RGBA) are `matching`.
    private func count(_ bytes: [UInt8], where matching: (UInt8, UInt8, UInt8) -> Bool) -> Int {
        bytes.withUnsafeBufferPointer { pixels in
            stride(from: 0, to: pixels.count, by: 4).reduce(0) { found, at in
                matching(pixels[at], pixels[at + 1], pixels[at + 2]) ? found + 1 : found
            }
        }
    }

    private func count(
        in image: UIImage, over rect: CGRect? = nil, where matching: (UInt8, UInt8, UInt8) -> Bool
    ) throws -> Int {
        count(try bytes(of: image, over: rect), where: matching)
    }

    /// The red of the views to hide, give or take a colour conversion, and nothing else that is on the
    /// screen in these tests.
    private func isRed(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
        red > 200 && green < 70 && blue < 70
    }

    /// Some of that red, as in a pixel that a block covers in part.
    private func isReddish(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
        Int(red) > Int(green) + 12 && Int(red) > Int(blue) + 12
    }

    /// #18181b, the block the annotate screen's hide tool paints, give or take a colour conversion.
    private func isTheBlock(_ pixel: [UInt8]) -> Bool {
        abs(Int(pixel[0]) - 24) <= 2 && abs(Int(pixel[1]) - 24) <= 2 && abs(Int(pixel[2]) - 27) <= 2 && pixel[3] == 255
    }

    private func assertIsTheBlock(
        _ image: UIImage, over rect: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let pixels = try pixels(of: image, in: rect)
        let odd = pixels.filter { !isTheBlock($0) }
        XCTAssertFalse(pixels.isEmpty, "\(what): no pixels there", file: file, line: line)
        XCTAssertTrue(odd.isEmpty, "\(what): \(odd.count) of \(pixels.count) pixels are not the block, e.g. \(odd.prefix(3))", file: file, line: line)
    }

    private func assertNoBlock(
        _ image: UIImage, over rect: CGRect, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let pixels = try pixels(of: image, in: rect)
        let block = pixels.filter(isTheBlock)
        XCTAssertFalse(pixels.isEmpty, "\(what): no pixels there", file: file, line: line)
        XCTAssertTrue(block.isEmpty, "\(what): \(block.count) of \(pixels.count) pixels are the block", file: file, line: line)
    }

    private func assertIs(
        _ image: UIImage, _ colour: (Int, Int, Int), over rect: CGRect, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let pixels = try pixels(of: image, in: rect)
        let odd = pixels.filter {
            abs(Int($0[0]) - colour.0) > 8 || abs(Int($0[1]) - colour.1) > 8 || abs(Int($0[2]) - colour.2) > 8
        }
        XCTAssertFalse(pixels.isEmpty, "\(what): no pixels there", file: file, line: line)
        XCTAssertTrue(odd.isEmpty, "\(what): \(odd.count) of \(pixels.count) pixels are not \(colour), e.g. \(odd.prefix(3))", file: file, line: line)
    }
}

/// Whether `Squares` masks its red view: `catchdevMask(masked)`, or `catchdevMask()` while it is `nil`.
private final class MaskModel: ObservableObject {
    @Published var masked: Bool?

    init(masked: Bool?) {
        self.masked = masked
    }
}

/// A red view right over a blue one, 120 by 60 points each, the red one masked as `model` says.
private struct Squares: View {
    @ObservedObject var model: MaskModel

    var body: some View {
        VStack(spacing: 0) {
            if let masked = model.masked {
                red.catchdevMask(masked)
            } else {
                red.catchdevMask()
            }
            Color(red: 0, green: 0, blue: 1).frame(width: 120, height: 60)
        }
        .ignoresSafeArea()
    }

    private var red: some View {
        Color(red: 1, green: 0, blue: 0).frame(width: 120, height: 60)
    }
}

/// 80 red rows in a navigation stack, masked as the README shows it: in a `List`, in a `ScrollView`, or in
/// a `List` on a tab.
private struct Rows: View {
    enum Layout: CaseIterable {
        case list, scrollView, listOnATab
    }

    let layout: Layout

    var body: some View {
        switch layout {
        case .list: stack(list)
        case .scrollView: stack(scrollView)
        case .listOnATab: TabView { stack(list).tabItem { Text("Messages") } }
        }
    }

    private var list: some View {
        List(0..<80, id: \.self) { row in
            Text("Message \(row)").listRowBackground(Color(red: 1, green: 0, blue: 0))
        }
        .listStyle(.plain)
        .catchdevMask()
        .navigationTitle("Messages")
    }

    private var scrollView: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<80, id: \.self) { row in
                    Text("Message \(row)")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color(red: 1, green: 0, blue: 0))
                }
            }
        }
        .catchdevMask()
        .navigationTitle("Messages")
    }

    @ViewBuilder private func stack<Content: View>(_ content: Content) -> some View {
        if #available(iOS 16, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }.navigationViewStyle(.stack)
        }
    }
}

/// `Squares` with its red view masked, and moved right by its own width with an `offset` written after
/// `catchdevMask()`.
private struct Moved: View {
    var body: some View {
        VStack(spacing: 0) {
            Color(red: 1, green: 0, blue: 0).frame(width: 120, height: 60)
                .catchdevMask()
                .offset(x: 120)
            Color(red: 0, green: 0, blue: 1).frame(width: 120, height: 60)
        }
        .ignoresSafeArea()
    }
}

/// How far `Sliding` moves its red view.
private final class SlideModel: ObservableObject {
    @Published var offset: CGFloat = 0
}

/// `Squares` with its red view masked, and moved right by `model.offset` with an `offset` written after
/// `catchdevMask()`.
private struct Sliding: View {
    @ObservedObject var model: SlideModel

    var body: some View {
        VStack(spacing: 0) {
            Color(red: 1, green: 0, blue: 0).frame(width: 120, height: 60)
                .catchdevMask()
                .offset(x: model.offset)
            Color(red: 0, green: 0, blue: 1).frame(width: 120, height: 60)
        }
        .ignoresSafeArea()
    }
}

/// Moves a view across in every frame of the screen, at `speed` points a second, with no animation, as
/// a scroll view moves its rows or an app's display link a view of its own, and stops it at the end of
/// `range`.
private final class EveryFrame: NSObject {
    private let view: UIView
    private let speed: CGFloat
    private let range: ClosedRange<CGFloat>
    private let start = CACurrentMediaTime()
    private var link: CADisplayLink?

    init(moving view: UIView, at speed: CGFloat, across range: ClosedRange<CGFloat>) {
        self.view = view
        self.speed = speed
        self.range = range
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(move))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Where the view's left edge is at `time`.
    func x(at time: CFTimeInterval) -> CGFloat {
        min(range.upperBound, range.lowerBound + CGFloat(time - start) * speed)
    }

    @objc private func move() {
        view.frame.origin.x = x(at: CACurrentMediaTime())
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}

/// `Squares` with its red view in a `drawingGroup()`, masked on the group.
private struct Grouped: View {
    var body: some View {
        VStack(spacing: 0) {
            Color(red: 1, green: 0, blue: 0).frame(width: 120, height: 60)
                .drawingGroup()
                .catchdevMask()
            Color(red: 0, green: 0, blue: 1).frame(width: 120, height: 60)
        }
        .ignoresSafeArea()
    }
}

/// A button whose words take a few lines, masked or not, in a `drawingGroup()` or not.
private struct Event: View {
    let masked: Bool
    var drawingGroup = false

    var body: some View {
        if drawingGroup { event.drawingGroup() } else { event }
    }

    @ViewBuilder private var event: some View {
        let button = Button("The main event, which takes a few lines") {}.padding(8)
        if masked { button.catchdevMask() } else { button }
    }
}
