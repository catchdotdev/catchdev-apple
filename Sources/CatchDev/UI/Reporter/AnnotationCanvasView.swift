#if canImport(UIKit)
import UIKit

/// The drawing surface for ``AnnotateViewController``. Captures box / arrow / pen / blur
/// gestures, renders them live, and flattens them onto the source image at native resolution.
///
/// Annotations are stored relative to the image (fractions of its width and height), not in
/// view points. A rotation or a window resize between drawing and Done moves the image within
/// this view; marks kept in view points then landed somewhere else on it, and a redaction
/// could fall off what it was drawn over and upload it uncovered.
///
/// **The "blur" tool hides, it does not blur.** People drag it over a password, a card number
/// or someone's name before they send the screenshot, so what it covers must be gone from the
/// image, not smeared. A blur or a mosaic keeps a function of the pixels underneath, and for
/// text that is enough to work back from: a mosaic of digits can be matched against mosaics of
/// every candidate digit. So the tool paints an opaque block (``redactionColor``), the same on
/// screen as in the exported image, exactly as the Android SDK does.
final class AnnotationCanvasView: UIView {
    enum Tool: String {
        case box, arrow, pen, blur
    }

    /// What the "blur" tool paints. Fully opaque: nothing under it shows through. The same
    /// near-black as the Android SDK's.
    static let redactionColor = UIColor(red: 24 / 255, green: 24 / 255, blue: 27 / 255, alpha: 1)

    /// Geometry is in image units: (0, 0) is the image's top-left corner, (1, 1) its
    /// bottom-right, whatever its size on screen.
    private enum Annotation {
        case pen(points: [CGPoint], color: UIColor)
        case box(rect: CGRect, color: UIColor)
        case arrow(from: CGPoint, to: CGPoint, color: UIColor)
        case blur(rect: CGRect)
    }

    var tool: Tool = .box
    var color: UIColor = .systemRed
    /// The aspect-fit rect the source image occupies in this view (set by the controller on
    /// every layout). Changing it redraws the marks in their new place.
    var displayedImageRect: CGRect = .zero {
        didSet { if displayedImageRect != oldValue { setNeedsDisplay() } }
    }

    private var annotations: [Annotation] = []
    private var current: Annotation?
    private var penPoints: [CGPoint] = []
    private var startPoint: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = false
        backgroundColor = .clear
        // Redraw on a size change instead of stretching the old drawing.
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first.flatMap({ imagePoint($0.location(in: self)) }) else { return }
        startPoint = point
        if tool == .pen { penPoints = [point] }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first.flatMap({ imagePoint($0.location(in: self)) }) else { return }
        switch tool {
        case .pen:
            penPoints.append(point)
            current = .pen(points: penPoints, color: color)
        case .box:
            current = .box(rect: rect(from: startPoint, to: point), color: color)
        case .arrow:
            current = .arrow(from: startPoint, to: point, color: color)
        case .blur:
            current = .blur(rect: rect(from: startPoint, to: point))
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let current { annotations.append(current) }
        current = nil
        penPoints = []
        setNeedsDisplay()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        current = nil
        penPoints = []
        setNeedsDisplay()
    }

    private func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    // MARK: - Image units

    /// A point in this view, in image units. Nil before the image has a place on screen.
    private func imagePoint(_ p: CGPoint) -> CGPoint? {
        let r = displayedImageRect
        guard r.width > 0, r.height > 0 else { return nil }
        return CGPoint(x: (p.x - r.minX) / r.width, y: (p.y - r.minY) / r.height)
    }

    private func imageRect(_ viewRect: CGRect) -> CGRect? {
        guard let origin = imagePoint(viewRect.origin),
              let corner = imagePoint(CGPoint(x: viewRect.maxX, y: viewRect.maxY)) else { return nil }
        return rect(from: origin, to: corner)
    }

    /// An image-unit point where the image is now: on screen, or in an image of `size`.
    private func place(_ u: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + u.x * frame.width, y: frame.minY + u.y * frame.height)
    }

    private func place(_ u: CGRect, in frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + u.minX * frame.width,
            y: frame.minY + u.minY * frame.height,
            width: u.width * frame.width,
            height: u.height * frame.height
        )
    }

    // MARK: - Live drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for annotation in annotations { drawLive(annotation, in: ctx) }
        if let current { drawLive(current, in: ctx) }
    }

    private func drawLive(_ annotation: Annotation, in ctx: CGContext) {
        let frame = displayedImageRect
        guard frame.width > 0, frame.height > 0 else { return }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch annotation {
        case let .pen(points, color):
            guard points.count > 1 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(4)
            ctx.move(to: place(points[0], in: frame))
            for p in points.dropFirst() { ctx.addLine(to: place(p, in: frame)) }
            ctx.strokePath()
        case let .box(r, color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(3)
            ctx.addPath(UIBezierPath(roundedRect: place(r, in: frame), cornerRadius: 6).cgPath)
            ctx.strokePath()
        case let .arrow(from, to, color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setFillColor(color.cgColor)
            ctx.setLineWidth(3)
            drawArrow(from: place(from, in: frame), to: place(to, in: frame), headLength: 16, in: ctx)
        case let .blur(r):
            // Opaque here too. The preview is what the user checks before trusting the tool,
            // so it must show the screenshot exactly as covered as the export will be.
            ctx.setFillColor(Self.redactionColor.cgColor)
            ctx.fill(place(r, in: frame))
        }
    }

    private func drawArrow(from: CGPoint, to: CGPoint, headLength: CGFloat, in ctx: CGContext) {
        ctx.move(to: from)
        ctx.addLine(to: to)
        ctx.strokePath()
        let angle = atan2(to.y - from.y, to.x - from.x)
        let spread: CGFloat = .pi / 7
        let p1 = CGPoint(x: to.x - headLength * cos(angle - spread), y: to.y - headLength * sin(angle - spread))
        let p2 = CGPoint(x: to.x - headLength * cos(angle + spread), y: to.y - headLength * sin(angle + spread))
        ctx.move(to: to)
        ctx.addLine(to: p1)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    /// Forget every mark, finished or under way, as when the screenshot under them is let go of.
    func removeAllMarks() {
        annotations = []
        current = nil
        penPoints = []
        setNeedsDisplay()
    }

    // MARK: - Flatten onto the native-resolution image

    func flatten(onto image: UIImage) -> UIImage {
        guard displayedImageRect.width > 0, displayedImageRect.height > 0 else { return image }
        // View points to image points, for line widths: a 3 pt stroke on screen exports as
        // thick, relative to the image, as it looked.
        let scale = image.size.width / displayedImageRect.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        return renderer.image { context in
            let ctx = context.cgContext
            image.draw(in: CGRect(origin: .zero, size: image.size))
            // In the order they were drawn, as on screen: a redaction covers the marks made
            // before it and is drawn over by the ones made after.
            let frame = CGRect(origin: .zero, size: image.size)
            for annotation in annotations {
                drawFlattened(annotation, in: frame, scale: scale, ctx: ctx)
            }
        }
    }

    private func drawFlattened(_ annotation: Annotation, in frame: CGRect, scale: CGFloat, ctx: CGContext) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch annotation {
        case let .pen(points, color):
            guard points.count > 1 else { return }
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(4 * scale)
            ctx.move(to: place(points[0], in: frame))
            for p in points.dropFirst() { ctx.addLine(to: place(p, in: frame)) }
            ctx.strokePath()
        case let .box(r, color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(3 * scale)
            ctx.addPath(UIBezierPath(roundedRect: place(r, in: frame), cornerRadius: 6 * scale).cgPath)
            ctx.strokePath()
        case let .arrow(from, to, color):
            ctx.setStrokeColor(color.cgColor)
            ctx.setFillColor(color.cgColor)
            ctx.setLineWidth(3 * scale)
            drawArrow(from: place(from, in: frame), to: place(to, in: frame),
                      headLength: 16 * scale, in: ctx)
        case let .blur(r):
            // Painted over the screenshot, so the exported pixels are the fill and nothing
            // else. Grown outwards to whole points first: an edge that cuts through a pixel
            // would be antialiased, which blends that pixel with what is under it.
            ctx.setFillColor(Self.redactionColor.cgColor)
            ctx.fill(place(r, in: frame).integral)
        }
    }
}

/// Test seam for the app-hosted unit tests: the package's own `swift test` target is
/// Foundation-only (macOS) and cannot see UIKit, so what the "blur" tool leaves in an image is
/// only checkable from the example app's unit tests.
@_spi(CatchDevTesting)
public enum CatchDevAnnotationTesting {
    /// `image` after one "blur" drag over `rect` (in the image's own points) and Done: the
    /// image the reporter attaches and uploads.
    public static func export(_ image: UIImage, redacting rect: CGRect) -> UIImage {
        canvas(for: image, redacting: rect).flatten(onto: image)
    }

    /// `image` after a "blur" drag over `rect` (view points) while the image sat at `drawnIn`
    /// in the annotate screen, then Done once a rotation or window resize had moved it to
    /// `exportedIn`. What is covered must not move with the layout.
    public static func export(
        _ image: UIImage, redacting rect: CGRect, drawnIn: CGRect, exportedIn: CGRect
    ) -> UIImage {
        let canvas = AnnotationCanvasView(frame: drawnIn.union(exportedIn).union(.zero))
        canvas.displayedImageRect = drawnIn
        canvas.addRedaction(rect)
        canvas.displayedImageRect = exportedIn
        return canvas.flatten(onto: image)
    }

    /// What the annotate screen shows for the same drag before Done: the canvas's own drawing
    /// over `image`.
    public static func preview(_ image: UIImage, redacting rect: CGRect) -> UIImage {
        let canvas = canvas(for: image, redacting: rect)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            image.draw(in: CGRect(origin: .zero, size: image.size))
            canvas.layer.render(in: context.cgContext)
        }
    }

    /// A canvas laid over `image` point for point and pixel for pixel, holding one finished
    /// "blur" annotation.
    private static func canvas(for image: UIImage, redacting rect: CGRect) -> AnnotationCanvasView {
        let canvas = AnnotationCanvasView(frame: CGRect(origin: .zero, size: image.size))
        canvas.contentScaleFactor = image.scale
        canvas.displayedImageRect = canvas.bounds
        canvas.addRedaction(rect)
        return canvas
    }
}

private extension AnnotationCanvasView {
    /// A finished "blur" drag over `rect`, in view points.
    func addRedaction(_ rect: CGRect) {
        guard let unit = imageRect(rect) else { return }
        annotations.append(.blur(rect: unit))
        setNeedsDisplay()
    }
}
#endif
