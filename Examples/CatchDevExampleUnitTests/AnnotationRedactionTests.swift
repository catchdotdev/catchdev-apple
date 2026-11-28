import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The annotate screen's "blur" tool is what people drag over a password, a card number or a
/// name before they send a screenshot. So what it covers has to be GONE from the image.
///
/// It used to draw a coarse mosaic of the pixels underneath (and, on screen, a translucent grey
/// you could read straight through). A mosaic is a function of what it hides, and for text that
/// is enough to work back from: a copy of its arithmetic recovered most of a row of hidden
/// digits. The property these tests pin is the one that rules every such scheme out: **the
/// pixels under a redaction are the same whatever was there.**
final class AnnotationRedactionTests: XCTestCase {
    private let size = CGSize(width: 120, height: 80)
    private let scale: CGFloat = 2

    // MARK: - Fixtures

    /// An image of `size` points at `scale`, built from one byte per pixel (black or white).
    private func image(_ pixel: (_ x: Int, _ y: Int) -> Bool) throws -> UIImage {
        let width = Int(size.width * scale), height = Int(size.height * scale)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where pixel(x, y) {
                let offset = (y * width + x) * 4
                bytes[offset] = 0; bytes[offset + 1] = 0; bytes[offset + 2] = 0
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }

    /// Stands in for a screenshot full of text: every pixel black or white, by a fixed
    /// pseudo-random sequence. Anything that keeps a trace of the source keeps a trace of this.
    private func noise(seed: UInt64) throws -> UIImage {
        var state = seed
        var bits: [Bool] = []
        let count = Int(size.width * scale) * Int(size.height * scale)
        bits.reserveCapacity(count)
        for _ in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bits.append((state >> 33) & 1 == 1)
        }
        let width = Int(size.width * scale)
        return try image { x, y in bits[y * width + x] }
    }

    private func blank() throws -> UIImage {
        try image { _, _ in false }
    }

    /// The image's pixels as RGBA bytes, at its native pixel size.
    private func pixels(of image: UIImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, bytes)
    }

    /// The pixels inside `rect` (in points) of `image`, row by row.
    private func pixels(of image: UIImage, in rect: CGRect) throws -> [[UInt8]] {
        let all = try pixels(of: image)
        var out: [[UInt8]] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let offset = (y * all.width + x) * 4
                out.append(Array(all.bytes[offset..<offset + 4]))
            }
        }
        return out
    }

    private func assertIsTheRedactionFill(
        _ pixels: [[UInt8]], _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        // #18181b, give or take the last bit of a colour conversion.
        let odd = pixels.filter { abs(Int($0[0]) - 24) > 1 || abs(Int($0[1]) - 24) > 1 || abs(Int($0[2]) - 27) > 1 || $0[3] != 255 }
        XCTAssertTrue(
            odd.isEmpty, "\(what): \(odd.count) of \(pixels.count) pixels are not the opaque fill, e.g. \(odd.prefix(3))",
            file: file, line: line
        )
    }

    // MARK: - The exported image

    func testTheExportedPixelsUnderARedactionDoNotDependOnWhatWasThere() throws {
        let hidden = CGRect(x: 20, y: 10, width: 60, height: 30)
        let exports = try [noise(seed: 1), noise(seed: 2), blank()].map {
            try pixels(of: CatchDevAnnotationTesting.export($0, redacting: hidden), in: hidden)
        }

        XCTAssertEqual(exports[0].count, Int(hidden.width * scale) * Int(hidden.height * scale))
        XCTAssertEqual(exports[0], exports[1], "two different screenshots must export identically under the redaction")
        XCTAssertEqual(exports[0], exports[2], "and identically to a blank one: nothing of the source is left")
        assertIsTheRedactionFill(exports[0], "the exported redaction")
    }

    /// A drag rarely lands on whole points. A pixel the box only partly covers would be blended
    /// with what is under it, so the fill is grown to cover every pixel it touches.
    func testARedactionCoversEveryPixelItTouchesAtItsEdges() throws {
        let dragged = CGRect(x: 20.3, y: 10.7, width: 60.4, height: 30.2)
        let touched = dragged.integral
        let exports = try [noise(seed: 3), blank()].map {
            try pixels(of: CatchDevAnnotationTesting.export($0, redacting: dragged), in: touched)
        }

        XCTAssertEqual(exports[0], exports[1], "an edge pixel still depends on the screenshot")
        assertIsTheRedactionFill(exports[0], "the whole touched area")
    }

    func testOutsideTheRedactionTheScreenshotIsUntouched() throws {
        let source = try noise(seed: 4)
        let hidden = CGRect(x: 20, y: 10, width: 60, height: 30)
        let exported = CatchDevAnnotationTesting.export(source, redacting: hidden)

        XCTAssertEqual(exported.size, source.size)
        XCTAssertEqual(exported.scale, source.scale, "still at native resolution")
        for untouched in [
            CGRect(x: 0, y: 0, width: 120, height: 10), // above
            CGRect(x: 0, y: 40, width: 120, height: 40), // below
            CGRect(x: 0, y: 10, width: 20, height: 30), // left
            CGRect(x: 80, y: 10, width: 40, height: 30), // right
        ] {
            XCTAssertEqual(
                try pixels(of: exported, in: untouched), try pixels(of: source, in: untouched),
                "\(untouched) changed"
            )
        }
    }

    /// Regression: marks were kept in view points, so a rotation or a window resize (iPad Split
    /// View, Stage Manager) between the drag and Done moved the image out from under them, and
    /// the redaction could miss what it was drawn over and upload it uncovered.
    func testARedactionStaysOnWhatItCoveredWhenTheLayoutChangesBeforeDone() throws {
        let source = try noise(seed: 6)
        let drawnIn = CGRect(x: 40, y: 0, width: 120, height: 80) // shown point for point, at x 40
        let exportedIn = CGRect(x: 300, y: 25, width: 60, height: 40) // after rotating: moved, half size
        let dragged = CGRect(x: 60, y: 10, width: 60, height: 30) // view points, over...
        let hidden = CGRect(x: 20, y: 10, width: 60, height: 30) // ...these image points
        let exported = CatchDevAnnotationTesting.export(
            source, redacting: dragged, drawnIn: drawnIn, exportedIn: exportedIn
        )

        assertIsTheRedactionFill(try pixels(of: exported, in: hidden), "what the drag covered")
        let below = CGRect(x: 0, y: 40, width: 120, height: 40)
        XCTAssertEqual(try pixels(of: exported, in: below), try pixels(of: source, in: below), "below it")
    }

    // MARK: - What the user sees before Done

    /// The preview is what the user checks before trusting the tool. It used to be a 35% grey
    /// wash, which shows the text it is supposed to hide.
    func testThePreviewIsAsOpaqueAsTheExport() throws {
        let hidden = CGRect(x: 20, y: 10, width: 60, height: 30)
        let previews = try [noise(seed: 5), blank()].map {
            try pixels(of: CatchDevAnnotationTesting.preview($0, redacting: hidden), in: hidden)
        }

        XCTAssertEqual(previews[0].count, Int(hidden.width * scale) * Int(hidden.height * scale))
        XCTAssertEqual(previews[0], previews[1], "the screenshot shows through the on-screen redaction")
        assertIsTheRedactionFill(previews[0], "the on-screen redaction")
    }
}
