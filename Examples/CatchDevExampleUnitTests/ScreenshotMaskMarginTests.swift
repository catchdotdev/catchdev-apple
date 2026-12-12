import UIKit
import XCTest
@testable import CatchDev

/// How far the block reaches around a masked view that moved while the window was drawn, as
/// `ScreenshotMask.blocks` works it out from where the view was as the drawing began and where it is
/// after, and from where the reporter saw it in the frames before. The view's way is made up here, so
/// the margin is exact. A test that takes screenshots of a moving view catches a late frame of the
/// screen only now and then (`ScreenshotMaskTests`).
final class ScreenshotMaskMarginTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// While an animation is attached to a view, the screen can show it a frame or two behind where its
    /// layers say. The block covers three frames of its way on either side, and 4 points more all
    /// round. Here the view went 20 points in a frame of the screen: 60 points in three.
    func testTheBlockOfAViewAnAnimationMovesCoversThreeFramesOfItsWay() throws {
        let secret = try showMasked()
        // An animation that changes nothing: what counts is that one is attached.
        let attached = CABasicAnimation(keyPath: "opacity")
        attached.fromValue = 1
        attached.toValue = 1
        attached.duration = 60
        secret.layer.add(attached, forKey: "attached")

        let (block, now) = try block(of: secret, after: 20, pointsIn: 1.0 / 60)
        XCTAssertEqual(block.minX, now.minX - 20 - 60 - 4, accuracy: 1, "behind where it was")
        XCTAssertEqual(block.maxX, now.maxX + 60 + 4, accuracy: 1, "ahead of where it is")
        XCTAssertEqual(block.minY, now.minY - 4, accuracy: 1, "above it")
        XCTAssertEqual(block.maxY, now.maxY + 4, accuracy: 1, "below it")
    }

    /// Where the SDK sees nothing that puts the screen behind a view (no animation is attached to it, and
    /// no screen around it is presented or dismissed), the block covers where it was and is, and one
    /// frame of its way around that.
    func testTheBlockOfAViewWithNoAnimationCoversAFrameOfItsWay() throws {
        let secret = try showMasked()

        let (block, now) = try block(of: secret, after: 20, pointsIn: 1.0 / 60)
        XCTAssertEqual(block.minX, now.minX - 20 - 20, accuracy: 1, "behind where it was")
        XCTAssertEqual(block.maxX, now.maxX + 20, accuracy: 1, "ahead of where it is")
        XCTAssertEqual(block.minY, now.minY, accuracy: 1, "above it")
        XCTAssertEqual(block.maxY, now.maxY, accuracy: 1, "below it")
    }

    /// An animation that doesn't move the view: the block is the view, and 4 points more all round.
    func testTheBlockOfAViewAtRestWithAnAnimationIsTheViewAndFourPoints() throws {
        let secret = try showMasked()
        let attached = CABasicAnimation(keyPath: "opacity")
        attached.fromValue = 1
        attached.toValue = 1
        attached.duration = 60
        secret.layer.add(attached, forKey: "attached")

        let (block, now) = try block(of: secret, after: 0, pointsIn: 1.0 / 60)
        XCTAssertEqual(block.minX, now.minX - 4, accuracy: 1, "left of it")
        XCTAssertEqual(block.maxX, now.maxX + 4, accuracy: 1, "right of it")
        XCTAssertEqual(block.minY, now.minY - 4, accuracy: 1, "above it")
        XCTAssertEqual(block.maxY, now.maxY + 4, accuracy: 1, "below it")
    }

    /// Where the reporter saw a view in the frames before (`seen`) is covered as well: the screen can
    /// show it there until it catches up. So is where it saw a view that is gone since.
    func testTheBlockCoversWhereTheReporterSawTheViewBefore() throws {
        let secret = try showMasked()
        let window = try XCTUnwrap(self.window)
        let id = ObjectIdentifier(secret), gone = ObjectIdentifier(UIView())
        let now = try XCTUnwrap(ScreenshotMask.places(in: window)[id], "precondition: the view is masked and drawn")
        let earlier = now.shown.offsetBy(dx: -90, dy: 40)
        let elsewhere = CGRect(x: 10, y: 20, width: 30, height: 40)

        let blocks = ScreenshotMask.blocks(in: window, before: [id: now], elapsed: 1.0 / 60, seen: [id: earlier, gone: elsewhere])

        XCTAssertEqual(blocks.count, 2, "one block over the view, one where the other was: \(blocks)")
        XCTAssertTrue(blocks.contains(now.shown.union(earlier).integral), "where the view is and was: \(blocks)")
        XCTAssertTrue(blocks.contains(elsewhere), "where the view that is gone was: \(blocks)")
    }

    /// A red view, 100 points square, masked, in a window of its own that the screen shows.
    private func showMasked() throws -> UIView {
        let root = UIViewController()
        root.view.backgroundColor = .white
        let secret = UIView(frame: CGRect(x: 100, y: 300, width: 100, height: 100))
        secret.backgroundColor = .red
        root.view.addSubview(secret)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        CatchDev.mask(secret)
        addTeardownBlock { CatchDev.unmask(secret) }
        // A layer has no copy as the screen shows it until its window has been drawn.
        let deadline = Date().addingTimeInterval(5)
        while secret.layer.presentation() == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertNotNil(secret.layer.presentation(), "precondition: the window is on the screen")
        return secret
    }

    /// The block over `view`, had the screen shown it `distance` points to the left of where it is
    /// `seconds` before, as the drawing of the window began. And where the screen shows it now.
    private func block(
        of view: UIView, after distance: CGFloat, pointsIn seconds: TimeInterval
    ) throws -> (block: CGRect, now: CGRect) {
        let window = try XCTUnwrap(self.window)
        let id = ObjectIdentifier(view)
        let now = try XCTUnwrap(ScreenshotMask.places(in: window)[id], "precondition: the view is masked and drawn")
        XCTAssertEqual(now.shown.size, view.bounds.size, "precondition: the screen shows the whole view")
        var before = now
        before.shown = now.shown.offsetBy(dx: -distance, dy: 0)
        let blocks = ScreenshotMask.blocks(in: window, before: [id: before], elapsed: seconds)
        XCTAssertEqual(blocks.count, 1, "precondition: one block, over the view: \(blocks)")
        return (try XCTUnwrap(blocks.first), now.shown)
    }
}
