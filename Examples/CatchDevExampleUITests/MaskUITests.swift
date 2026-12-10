import XCTest

/// The member's loyalty card on CafeFinder's Profile tab is masked (`catchdevMask()`): a report's
/// screenshot has a block where it is, and for the rest the tab is as it was.
final class MaskUITests: XCTestCase {
    private let card = "Loyalty card CF 0473 8812"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launchOnTheProfileTab() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-CatchDevUITest", "-CatchDevSwiftUIHost"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Cafés near you"].waitForExistence(timeout: 60), "Example app should launch")
        app.tabBars.buttons["Profile"].tap()
        XCTAssertTrue(app.staticTexts["Ana"].waitForExistence(timeout: 10), "Profile should open")
        return app
    }

    /// The block is drawn in the screenshot only. VoiceOver reads the card as before, and finds nothing
    /// of the mask: its two views in the card's corners have no size, and would be elements of none
    /// there.
    func testTheMaskAddsNothingThatVoiceOverFinds() throws {
        let app = launchOnTheProfileTab()

        XCTAssertTrue(app.staticTexts[card].exists, "VoiceOver reads the card")
        let elements = try elements(of: app.snapshot())
        let cardFrame = try XCTUnwrap(elements.first { $0.label == card }?.frame, "precondition: the card is among the elements")
        let corners = cardFrame.insetBy(dx: -1, dy: -1)
        let empty = elements.filter { ($0.frame.width == 0 || $0.frame.height == 0) && corners.contains($0.frame.origin) }
        XCTAssertEqual(empty.map(\.description), [], "elements of no size in the card's corners")
    }

    /// Shake on the Profile tab and send: the screenshot that reaches the server has the block where the
    /// card is, and the rest of the tab as it was.
    func testTheScreenshotThatIsSentHasTheBlockOverTheCard() throws {
        let app = launchOnTheProfileTab()
        let cardFrame = app.staticTexts[card].frame, nameFrame = app.staticTexts["Ana"].frame

        shake()
        let message = app.textViews["catchdev.reporter.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20), "Reporter should appear")
        message.tap()
        message.typeText("From Profile")
        app.buttons["catchdev.reporter.send"].tap()
        XCTAssertTrue(app.overlay("catchdev.reporter.success").waitForExistence(timeout: 90), "No success screen after Send")
        waitForProbe("lastMessage", in: app, toRead: "From Profile", "The report should arrive")

        let screenshot = try latestUpload(from: app)
        let scale = CGFloat(screenshot.width) / app.frame.width
        let covered = try share(of: screenshot, in: cardFrame.insetBy(dx: 2, dy: 2), scale: scale, matches: isTheBlock)
        XCTAssertGreaterThan(covered, 0.98, "the card, in the screenshot")
        let beside = try share(of: screenshot, in: nameFrame, scale: scale, matches: isTheBlock)
        XCTAssertLessThan(beside, 0.5, "Ana's name, beside the card, in the screenshot")
    }

    // MARK: - Helpers

    /// #18181b, the block, give or take what JPEG does to it.
    private func isTheBlock(_ pixel: (r: Int, g: Int, b: Int)) -> Bool {
        abs(pixel.r - 24) <= 12 && abs(pixel.g - 24) <= 12 && abs(pixel.b - 27) <= 12
    }

    private struct Element: CustomStringConvertible {
        let type: XCUIElement.ElementType
        let label: String
        let frame: CGRect
        var description: String { "\(type.rawValue) \"\(label)\" \(frame)" }
    }

    private func elements(of snapshot: XCUIElementSnapshot) throws -> [Element] {
        [Element(type: snapshot.elementType, label: snapshot.label, frame: snapshot.frame)]
            + (try snapshot.children.flatMap { try elements(of: $0) })
    }

    /// The image the example app's mock server received last: the screenshot of the report.
    private func latestUpload(from app: XCUIApplication) throws -> CGImage {
        let port = app.probe("mockPort").label
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/latest-upload"))
        var received: Data?
        let done = expectation(description: "the upload, read back")
        URLSession.shared.dataTask(with: url) { data, _, _ in
            received = data
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 20)
        let data = try XCTUnwrap(received, "the mock server gave nothing back")
        return try XCTUnwrap(UIImage(data: data)?.cgImage, "the upload is no image (\(data.count) bytes)")
    }

    /// The share of the pixels of `image` in `rect` (in points of a screen of `scale`) that `matches`.
    private func share(
        of image: CGImage, in rect: CGRect, scale: CGFloat, matches: ((r: Int, g: Int, b: Int)) -> Bool
    ) throws -> Double {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var all = 0, matching = 0
        for y in Int((rect.minY * scale).rounded(.up))..<min(height, Int((rect.maxY * scale).rounded(.down))) {
            for x in Int((rect.minX * scale).rounded(.up))..<min(width, Int((rect.maxX * scale).rounded(.down))) {
                let offset = (y * width + x) * 4
                all += 1
                if matches((Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]))) { matching += 1 }
            }
        }
        XCTAssertGreaterThan(all, 0, "no pixels in \(rect)")
        return all == 0 ? 0 : Double(matching) / Double(all)
    }
}
