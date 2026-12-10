#if canImport(UIKit)
import SwiftUI
import UIKit

public extension View {
    /// Hide this view in the screenshot the reporter takes. The screenshot gets an opaque block where
    /// the view is, before your user or the annotate screen sees it, and the user can't take the block
    /// away.
    ///
    /// ```swift
    /// MessageList(messages: messages)
    ///     .catchdevMask()
    /// ```
    ///
    /// `catchdevMask(false)` shows the view again, so the block can come and go:
    /// `.catchdevMask(isPrivate)`.
    ///
    /// The block covers the frame the view is laid out in, wherever it is in the window, while the view
    /// is drawn. `offset`, `scaleEffect` and `rotationEffect` move what is drawn and not the frame: write
    /// this modifier before them, and the block moves with the view. What is drawn outside the frame,
    /// such as a shadow, isn't covered. Inside a `drawingGroup()`, which SwiftUI draws as one image, the
    /// modifier finds nothing to cover: put it on the group, `.drawingGroup().catchdevMask()`. Screen
    /// recordings aren't masked.
    ///
    /// The modifier adds nothing that can be seen, tapped or read by VoiceOver, and changes no layout.
    /// Outside SwiftUI, use ``CatchDev/mask(_:)``.
    func catchdevMask(_ masked: Bool = true) -> some View {
        modifier(MaskModifier(masked: masked))
    }
}

private struct MaskModifier: ViewModifier {
    let masked: Bool

    func body(content: Content) -> some View {
        content.background { MaskedArea(masked: masked) }
    }
}

/// As large as the view that is masked, with a marker where it begins and the other corner where it
/// ends, as `catchdevScreen` has them, and for the same reasons (`ScreenMarker`).
private struct MaskedArea: View {
    let masked: Bool
    @StateObject private var corner = OtherCorner()

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) { MaskMarkerView(masked: masked, corner: corner).withNothingToSee() }
            .overlay(alignment: .bottomTrailing) { OtherCornerView(corner: corner).withNothingToSee() }
    }
}

private struct MaskMarkerView: UIViewRepresentable {
    let masked: Bool
    let corner: OtherCorner

    func makeUIView(context: Context) -> MaskMarker { MaskMarker(corner: corner) }

    func updateUIView(_ marker: MaskMarker, context: Context) {
        if masked {
            ScreenshotMask.add(marker)
        } else {
            ScreenshotMask.remove(marker)
        }
    }
}

/// The empty view behind `catchdevMask(_:)`, in the corner where the view it hides begins.
final class MaskMarker: UIView {
    private let corner: OtherCorner

    fileprivate init(corner: OtherCorner) {
        self.corner = corner
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The view this hides, from this corner of it to the other one, in this view's points.
    var area: CGRect { corner.area(from: self) }
}

/// The views to hide in screenshots: those the app gives ``CatchDev/mask(_:)``, and the markers of
/// `catchdevMask(_:)`. Main thread only.
enum ScreenshotMask {
    /// Held weakly: a view that has gone has nothing left to hide.
    private static let views = NSHashTable<UIView>.weakObjects()

    static func add(_ view: UIView) { views.add(view) }

    static func remove(_ view: UIView) { views.remove(view) }

    /// Paint over each masked view that `window` draws, in an image of the window that `context` holds,
    /// in its points. The block is the one the annotate screen's hide tool paints.
    static func cover(in window: UIWindow, on context: CGContext) {
        let areas = self.areas(in: window)
        guard !areas.isEmpty else { return }
        context.setFillColor(AnnotationCanvasView.redactionColor.cgColor)
        context.fill(areas)
    }

    /// Where `window` draws a masked view, in its points, rounded out to whole points and cut to the
    /// window: where the view is, and where the screen shows it while an animation moves it or fades it
    /// out. The screenshot is of the screen. When in doubt, more is covered, never less.
    static func areas(in window: UIWindow) -> [CGRect] {
        views.allObjects.compactMap { view in
            // The screenshot is of `window` alone. A block for a view in another window would hide what
            // `window` shows in its place.
            guard view.window === window else { return nil }
            let local = (view as? MaskMarker)?.area ?? drawnBounds(of: view.layer)
            guard !local.isEmpty else { return nil }

            let now = isDrawn(view.layer) ? view.convert(local, to: window) : CGRect.null
            let shown = view.layer.presentation().map { shownArea(local, of: $0, in: window) } ?? .null
            let inWindow = now.union(shown).intersection(window.bounds)
            return inWindow.isEmpty ? nil : inWindow.integral
        }
    }

    /// Whether `layer` is drawn: neither it nor a layer it is in is hidden or fully transparent.
    private static func isDrawn(_ layer: CALayer) -> Bool {
        sequence(first: layer, next: \.superlayer).allSatisfy { !$0.isHidden && $0.opacity > 0 }
    }

    /// `local`, a rect of `presented`, in `window`'s points, as the screen shows them. `.null` when the
    /// screen shows it hidden or fully transparent.
    private static func shownArea(_ local: CGRect, of presented: CALayer, in window: UIWindow) -> CGRect {
        guard isDrawn(presented),
              let top = sequence(first: presented, next: \.superlayer).first(where: { $0.model() === window.layer })
        else { return .null }
        return presented.convert(local, to: top)
    }

    /// What `layer` draws, in its own points: its bounds, and what its sublayers draw outside them when
    /// it doesn't clip them. `.null` when that is nothing.
    private static func drawnBounds(of layer: CALayer) -> CGRect {
        let bounds = layer.bounds.isEmpty ? CGRect.null : layer.bounds
        guard !layer.masksToBounds else { return bounds }
        return (layer.sublayers ?? []).reduce(bounds) { drawn, sublayer in
            guard !sublayer.isHidden, sublayer.opacity > 0 else { return drawn }
            let inner = drawnBounds(of: sublayer)
            return inner.isNull ? drawn : drawn.union(sublayer.convert(inner, to: layer))
        }
    }
}
#endif
