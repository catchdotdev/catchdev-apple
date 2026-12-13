import XCTest
import notify

/// What the UI test classes share: reading the example app's debug probe, and waiting on a
/// condition instead of a fixed time (the simulator is slow when the machine is busy).
extension XCUIApplication {
    /// One of the app's `catchdev.debug.*` labels (see `DebugProbeView`): what the mock server
    /// received, or what `CatchDev.onFeedbackSent` told the app.
    func probe(_ name: String) -> XCUIElement {
        staticTexts["catchdev.debug.\(name)"]
    }

    /// The reporter's success or saved-for-later screen, by its accessibility id.
    func overlay(_ identifier: String) -> XCUIElement {
        descendants(matching: .any)[identifier]
    }
}

extension XCTestCase {
    /// Shake the simulator, as Simulator's Device → Shake does. (On a device, nobody listens.)
    func shake() {
        notify_post("com.apple.UIKit.SimulatorShake")
    }

    /// Wait until `condition` holds; `false` if it still doesn't after `timeout`.
    @discardableResult
    func wait(timeout: TimeInterval, until condition: @escaping () -> Bool) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() }, object: nil
        )
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Wait for `element` to leave the screen.
    func waitForDisappearance(
        of element: XCUIElement, timeout: TimeInterval = 15, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(wait(timeout: timeout) { !element.exists }, message, file: file, line: line)
    }

    /// Wait for a probe label to read `expected`, and say what it read if it never does.
    func waitForProbe(
        _ name: String, in app: XCUIApplication, toRead expected: String, timeout: TimeInterval = 30,
        _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let label = app.probe(name)
        let matched = wait(timeout: timeout) { label.exists && label.label == expected }
        XCTAssertTrue(
            matched, "\(message) (\(name) reads \"\(label.exists ? label.label : "nothing")\", expected \"\(expected)\")",
            file: file, line: line
        )
    }
}

/// Reading back the screenshot a report was sent with, from the example app's mock server.
extension XCTestCase {
    /// The image the example app's mock server received last: the screenshot of the report.
    func latestUpload(from app: XCUIApplication) throws -> CGImage {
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
    func share(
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
