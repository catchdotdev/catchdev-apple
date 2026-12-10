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
        let host = try XCTUnwrap(window?.rootViewController)
        let card = { host.presentedViewController.flatMap { self.find(CatchDevReporterAccessibility.attachment(0), in: $0.view) } }
        spin(until: { card() != nil })
        let shot = try XCTUnwrap(card()?.subviews.compactMap { ($0 as? UIImageView)?.image }.first, "the reporter has no screenshot")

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

    /// SwiftUI draws a `drawingGroup()` as one image, with no views in it, so a `catchdevMask()` inside
    /// one finds nothing to cover. On the group, as the README says, it covers the group.
    func testCatchdevMaskOnADrawingGroupCoversTheGroup() throws {
        let squares = showSwiftUI(Grouped())

        let shot = try screenshot()

        try assertIsTheBlock(shot, over: squares.secret, "the group")
        try assertIs(shot, blue, over: squares.neighbour, "the view under it")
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

    /// Where `view` is in its window.
    private func place(of view: UIView) -> CGRect {
        view.convert(view.bounds, to: nil)
    }

    /// The screenshot the reporter would take now, once the screen shows what the test changed.
    private func screenshot(file: StaticString = #filePath, line: UInt = #line) throws -> UIImage {
        window?.layoutIfNeeded()
        CATransaction.flush()
        spin(until: { false }, timeout: 0.2)
        return try XCTUnwrap(CatchDevReporterTesting.captureScreen(), "the screen couldn't be captured", file: file, line: line)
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
