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
    /// is drawn. It follows the view while an animation, a push, a pop or a sheet moves it, resizes it
    /// or fades it out. The screen can show a view that moves some frames behind where it is, so while
    /// a masked view moves, the reporter waits to take its screenshot until every masked view has
    /// stayed where it is for a quarter of a second, and a second at most. It waits as well for a view
    /// whose animation has not begun to move it yet. The block covers wherever the view was in that
    /// time. Where the frame meets the edge of the safe area, the block goes on to the edge of
    /// the window, under the bars, where the rows of a `List` or a `ScrollView` are drawn too.
    /// `offset`, `scaleEffect` and `rotationEffect` move what is drawn and not the frame: write this
    /// modifier before them, and the block moves with the view. What is drawn outside the frame, such
    /// as a shadow, isn't covered. Inside a `drawingGroup()`, which SwiftUI draws as one image, the
    /// modifier finds nothing to cover: put it on the group, `.drawingGroup().catchdevMask()`. Screen
    /// recordings aren't masked.
    ///
    /// The block hides pixels only. A report names its screen, and the screens before it, by their
    /// titles, `navigationTitle` included: name a screen whose title shows what you mask with
    /// `catchdevScreen(_:)`.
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
        // A `List` or a `ScrollView` is laid out inside the safe area, and draws its rows under the bars
        // too, so where the view meets the safe area's edge, the block goes on to the window's.
        content.background { MaskedArea(masked: masked).ignoresSafeArea() }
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

    /// The same, as the screen shows it, in the points of this view's presentation layer.
    var shownArea: CGRect { corner.area(from: self, shown: true) }
}

/// The views to hide in screenshots: those the app gives ``CatchDev/mask(_:)``, and the markers of
/// `catchdevMask(_:)`. They are added and removed on any thread, and looked for on the main thread, as
/// the screenshot is taken.
enum ScreenshotMask {
    /// Held weakly, as a view that has gone has nothing left to hide, and by identity, so that nothing of
    /// a view runs on the thread that masks it.
    private static let views = NSHashTable<UIView>(options: [.weakMemory, .objectPointerPersonality])
    private static let lock = NSLock()

    static func add(_ view: UIView) {
        lock.lock()
        defer { lock.unlock() }
        views.add(view)
    }

    static func remove(_ view: UIView) {
        lock.lock()
        defer { lock.unlock() }
        views.remove(view)
    }

    private static var masked: [UIView] {
        lock.lock()
        defer { lock.unlock() }
        return views.allObjects
    }

    /// Where `window` draws a masked view, in its points: where the view's frame puts it (`laidOut`),
    /// and where the screen shows it (`shown`). They differ while an animation moves the view, resizes
    /// it or fades it out, and until a change made in this turn of the run loop reaches the screen.
    /// `.null` where it isn't drawn. And whether the screen can be behind `shown`
    /// (``mayBeBehind(_:)``).
    struct Place {
        var laidOut = CGRect.null
        var shown = CGRect.null
        var mayBeBehind = false
        /// Whether the screen the view is on is being pushed, popped, presented or dismissed
        /// (``isInTransition(_:)``).
        var inTransition = false
        /// Whether an animation can still move the view (``motion(of:)``).
        var motion = Motion.atRest
    }

    /// An animation that is kept on its layer once it has ended, as its layer has it at one moment.
    struct KeptAnimation: Hashable {
        let layer: ObjectIdentifier
        let key: String
        let beginTime: CFTimeInterval
    }

    /// Whether the animations on a view's layer and on the layers around it can still move it.
    enum Motion: Equatable {
        /// None can: there are none, they have ended and are kept, or their time is stopped.
        case atRest
        /// One is still to begin or is running, or can't be told.
        case onItsWay
        /// None can, if these have begun when they say. Core Animation writes the time an animation
        /// begins into it when it takes it on, and until then the time read there is not one yet:
        /// they are to be believed once they read the same in two frames of the screen.
        case atRestIfBegun(Set<KeptAnimation>)
    }

    /// Whether the animations on `layer` and on the layers it is in can still move it.
    ///
    /// A view that the screen shows away from where its frame puts it is on its way there while an
    /// animation is still to begin or is running. It is at rest, for as long as it likes, when its
    /// animations have ended and are kept (`isRemovedOnCompletion` of `false`, with a `fillMode` that
    /// holds the end), and when time is stopped: an animator that is paused (its animations have
    /// `speed` 0), or `speed` 0 on the layer or on one it is in.
    ///
    /// An animation that is removed when it ends has not ended while it is there. One that is kept
    /// has ended by its own times, in its layer's time: when it began, and how long it runs with its
    /// repeats. Where that can't be told, the view counts as on its way: waiting is the safe side.
    static func motion(of layer: CALayer) -> Motion {
        let chain = Array(sequence(first: layer, next: \.superlayer))
        // Time stands still on a layer of speed 0, for its own animations and all inside it.
        let moving = chain.lastIndex { $0.speed == 0 }.map { chain[($0 + 1)...] } ?? chain[...]
        var kept: Set<KeptAnimation> = []
        for layer in moving {
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else { continue }
                if animation.speed == 0 { continue }
                guard !animation.isRemovedOnCompletion, animation.beginTime > 0,
                      let length = length(of: animation), now > animation.beginTime + length
                else { return .onItsWay }
                kept.insert(KeptAnimation(layer: ObjectIdentifier(layer), key: key, beginTime: animation.beginTime))
            }
        }
        return kept.isEmpty ? .atRest : .atRestIfBegun(kept)
    }

    /// How long `animation` runs from when it begins, with its repeats, in its layer's time, and a
    /// frame of the screen more. `nil` when it has no end or none that can be told.
    private static func length(of animation: CAAnimation) -> CFTimeInterval? {
        guard animation.duration > 0, animation.duration.isFinite, animation.speed > 0 else { return nil }
        var length = animation.duration * (animation.autoreverses ? 2 : 1)
        if animation.repeatDuration > 0 {
            length = animation.repeatDuration
        } else if animation.repeatCount > 0 {
            length *= CFTimeInterval(animation.repeatCount)
        }
        guard length.isFinite, length < 24 * 60 * 60 else { return nil }
        return length / CFTimeInterval(animation.speed) + 1.0 / 60
    }

    /// Where `window` draws each masked view now.
    ///
    /// The layers as the screen shows them are worked out once in a transaction, when they are first
    /// asked for, and read the same until it ends. With `flush`, the transaction in progress ends first,
    /// which makes them those of now: the reporter reads them before and after it draws the window, in
    /// one turn of the run loop. In each frame of the screen as the reporter waits (`MaskWatch`), they
    /// are those of that frame already, and ending the app's transaction there could put on the screen
    /// in two frames what the app changes in one.
    static func places(in window: UIWindow, flush: Bool = true) -> [ObjectIdentifier: Place] {
        let views = masked
        guard !views.isEmpty else { return [:] }
        if flush { CATransaction.flush() }
        var places: [ObjectIdentifier: Place] = [:]
        for view in views {
            // A window that is masked is masked whole.
            if view === window {
                places[ObjectIdentifier(view)] = Place(laidOut: window.bounds)
                continue
            }
            var place = Place()
            // The screenshot is of `window` alone. A block for a view in another window would hide what
            // `window` shows in its place.
            if view.window === window, isDrawn(view.layer) {
                let area = (view as? MaskMarker)?.area ?? drawnBounds(of: view.layer)
                if !area.isEmpty { place.laidOut = view.convert(area, to: window) }
            }
            // The layers as the screen shows them. A view whose own frame is empty, or that is hidden or
            // transparent, at the end of an animation is still on the screen until it ends.
            if let presented = view.layer.presentation(), isDrawn(presented),
               let top = sequence(first: presented, next: \.superlayer).first(where: { $0.model() === window.layer }) {
                let area = (view as? MaskMarker)?.shownArea ?? drawnBounds(of: presented)
                if !area.isEmpty { place.shown = presented.convert(area, to: top) }
            }
            guard !place.laidOut.isNull || !place.shown.isNull else { continue }
            place.mayBeBehind = mayBeBehind(view)
            place.inTransition = isInTransition(view)
            place.motion = motion(of: view.layer)
            places[ObjectIdentifier(view)] = place
        }
        return places
    }

    /// The blocks to paint over an image of `window`, in its points, rounded out to whole points and cut
    /// to the window. When in doubt, more is covered, never less.
    ///
    /// The screen goes on while the window is drawn, which takes a frame of the screen or a few, and
    /// the drawing catches it at a moment in between: `before` is where the masked views were as the
    /// drawing began (``places(in:)``), and `elapsed` the seconds it took. The block of a view that
    /// moved meanwhile covers where it was then, where it is now and the way between, and around that,
    /// as far as the view goes in a frame of the screen: a view that turned back on its way, and went
    /// further than both places by as much, is covered too. Where the screen can be behind the layers
    /// (``mayBeBehind(_:)``), as far as the view goes in ``framesLate`` frames instead, and the block is
    /// ``behind`` points larger on every side, for when the layers say the view has stopped.
    ///
    /// `seen` is where each view was in the frames before, as the reporter looked
    /// (`ScreenshotCapturer.captureOnceShown`), and the block covers that too: the screen can show a
    /// view where it was some frames before, and a view that is gone, until it catches up.
    static func blocks(
        in window: UIWindow, before: [ObjectIdentifier: Place], elapsed: TimeInterval, seen: [ObjectIdentifier: CGRect] = [:]
    ) -> [CGRect] {
        let after = places(in: window)
        // A view that turned back while the window was drawn went faster than it seems to have: how
        // fast it goes is read again a millisecond later.
        var later: [ObjectIdentifier: Place] = [:], gap: TimeInterval = 0
        if after.contains(where: { before[$0.key]?.shown != $0.value.shown }) {
            let start = CACurrentMediaTime()
            while CACurrentMediaTime() - start < 0.001 {}
            later = places(in: window)
            gap = CACurrentMediaTime() - start
        }
        return Set(before.keys).union(after.keys).union(seen.keys).compactMap { id in
            let early = before[id] ?? Place(), late = after[id] ?? Place()
            var block = early.laidOut.union(late.laidOut).union(early.shown).union(late.shown).union(seen[id] ?? .null)
            let mayBeBehind = early.mayBeBehind || late.mayBeBehind
            if !early.shown.isNull, !late.shown.isNull {
                var speed = self.speed(from: early.shown, to: late.shown, in: elapsed)
                if let next = later[id]?.shown, !next.isNull {
                    let now = self.speed(from: late.shown, to: next, in: gap)
                    speed = CGVector(dx: max(speed.dx, now.dx), dy: max(speed.dy, now.dy))
                }
                // As far as that is in a frame of the screen, at 60 a second, or in a few where a frame of
                // the screen can come late.
                let seconds = (mayBeBehind ? framesLate : 1) / 60
                let way = early.shown.union(late.shown)
                block = block.union(way.insetBy(dx: -speed.dx * seconds, dy: -speed.dy * seconds))
            }
            // A screen in a transition: all of the way it has come (``wayCome(by:in:)``).
            for place in [early, late] where place.inTransition {
                block = block.union(wayCome(by: place, in: window.bounds))
            }
            if mayBeBehind {
                block = block.insetBy(dx: -behind, dy: -behind)
            }
            let inWindow = block.intersection(window.bounds)
            return inWindow.isEmpty ? nil : inWindow.integral
        }
    }

    /// Paint `blocks` over the image that `context` holds. The block is the one the annotate screen's
    /// hide tool paints.
    static func paint(_ blocks: [CGRect], on context: CGContext) {
        guard !blocks.isEmpty else { return }
        context.setFillColor(AnnotationCanvasView.redactionColor.cgColor)
        context.fill(blocks)
    }

    /// How far behind the layers the screen can show a view, in points. In the last frame of a push or
    /// a sheet, the layers say the view has stopped while the screen shows it a frame before: a point
    /// and a third at most where this was measured.
    private static let behind: CGFloat = 4

    /// How many frames of the screen the block of a view that may be behind (``mayBeBehind(_:)``) covers
    /// of its way, around where it was and is as the window is drawn. A frame of the screen can come
    /// late, and the screen then shows the view where it was some frames before: on iOS 16.4 in CI
    /// (Dec 10, 2026), a strip of a view on a sheet showed about 16 points past a block that covered one
    /// frame of its way, and on iOS 15.5 (Dec 11) up to 100 points. So the reporter also covers where it
    /// saw the view in the frames before (`ScreenshotCapturer.stillFor`), and takes its screenshot while
    /// a view moves only when the view hasn't stopped within a second.
    private static let framesLate: CGFloat = 3

    /// Whether the screen can show `view` behind where its layers say it is, by a frame, or a few when a
    /// frame of the screen comes late: while an animation is attached to it or to a view it is in, and
    /// while the screen it is on is pushed, popped, presented or dismissed, which moves it with no
    /// animation of its own on iOS 27.
    private static func mayBeBehind(_ view: UIView) -> Bool {
        sequence(first: view as UIResponder, next: \.next).contains { responder in
            if let view = responder as? UIView { return !(view.layer.animationKeys() ?? []).isEmpty }
            return (responder as? UIViewController)?.transitionCoordinator != nil
        }
    }

    /// Whether the screen `view` is on is being pushed, popped, presented or dismissed.
    private static func isInTransition(_ view: UIView) -> Bool {
        sequence(first: view as UIResponder, next: \.next).contains {
            ($0 as? UIViewController)?.transitionCoordinator != nil
        }
    }

    /// The way a view on a screen in a transition has come, as far as the window goes: from where the
    /// layers show it, away from where its frame puts it, which is where it will stop.
    ///
    /// In a push or a pop the screen can be behind the layers by more than a few frames. The layers
    /// count the time from when the app started the transition, and the screen from when it got to
    /// show it, which is later, and stays that much later to the end. On iOS 26.5, where a push starts
    /// fast, a view showed up to 50 points behind a block that covered three frames of its way
    /// (Dec 13, 2026). How far behind can't be known, and behind is always back the way the view came:
    /// so all of that way is covered.
    private static func wayCome(by place: Place, in window: CGRect) -> CGRect {
        guard !place.shown.isNull, !place.laidOut.isNull else { return .null }
        var way = place.shown
        let across = place.shown.midX - place.laidOut.midX, down = place.shown.midY - place.laidOut.midY
        if across > 0.01 { way = way.union(CGRect(x: way.minX, y: way.minY, width: max(window.maxX - way.minX, 0), height: way.height)) }
        if across < -0.01 { way = way.union(CGRect(x: window.minX, y: way.minY, width: max(way.maxX - window.minX, 0), height: way.height)) }
        if down > 0.01 { way = way.union(CGRect(x: way.minX, y: way.minY, width: way.width, height: max(window.maxY - way.minY, 0))) }
        if down < -0.01 { way = way.union(CGRect(x: way.minX, y: window.minY, width: way.width, height: max(way.maxY - window.minY, 0))) }
        return way
    }

    /// How fast something that went from `early` to `late` in `seconds` went, in points a second: across
    /// and down, by the edge that went furthest.
    private static func speed(from early: CGRect, to late: CGRect, in seconds: TimeInterval) -> CGVector {
        let time = CGFloat(max(seconds, 0.001))
        return CGVector(
            dx: max(abs(late.minX - early.minX), abs(late.maxX - early.maxX)) / time,
            dy: max(abs(late.minY - early.minY), abs(late.maxY - early.maxY)) / time
        )
    }

    /// Whether `layer` is drawn: neither it nor a layer it is in is hidden or fully transparent.
    private static func isDrawn(_ layer: CALayer) -> Bool {
        sequence(first: layer, next: \.superlayer).allSatisfy { !$0.isHidden && $0.opacity > 0 }
    }

    /// What `layer` draws, in its own points: its bounds, and, when it doesn't clip to them, what it and
    /// its sublayers draw outside them: a picture larger than the layer, the path of a shape layer, a
    /// shadow. `.null` when that is nothing.
    private static func drawnBounds(of layer: CALayer) -> CGRect {
        let bounds = layer.bounds.isEmpty ? CGRect.null : layer.bounds
        guard !layer.masksToBounds else { return bounds }
        var drawn = bounds.union(picture(of: layer)).union(path(of: layer))
        for sublayer in layer.sublayers ?? [] where !sublayer.isHidden && sublayer.opacity > 0 {
            let inner = drawnBounds(of: sublayer)
            if !inner.isNull { drawn = drawn.union(sublayer.convert(inner, to: layer)) }
        }
        return drawn.union(shadow(of: layer, casting: drawn))
    }

    /// Where the picture that `layer` shows is drawn, when it can reach outside the layer: at its own
    /// size, as an image view in `.center` or `.top` shows it, or scaled to fill, as in
    /// `.scaleAspectFill`. `.null` otherwise.
    private static func picture(of layer: CALayer) -> CGRect {
        guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return .null }
        let image = contents as! CGImage
        let scale = layer.contentsScale > 0 ? layer.contentsScale : 1
        let size = CGSize(
            width: CGFloat(image.width) / scale * layer.contentsRect.width,
            height: CGFloat(image.height) / scale * layer.contentsRect.height
        )
        let bounds = layer.bounds, gravity = layer.contentsGravity
        guard size.width > 0, size.height > 0, gravity != .resize, gravity != .resizeAspect else { return .null }
        if gravity == .resizeAspectFill {
            let fill = max(bounds.width / size.width, bounds.height / size.height)
            return CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
                .insetBy(dx: -size.width * fill / 2, dy: -size.height * fill / 2)
        }
        let x = [.left, .topLeft, .bottomLeft].contains(gravity) ? bounds.minX
            : [.right, .topRight, .bottomRight].contains(gravity) ? bounds.maxX - size.width
            : bounds.midX - size.width / 2
        let atOneEdge = CGRect(x: x, y: bounds.minY, width: size.width, height: size.height)
        // Which of top and bottom is which depends on how the layer is flipped: either.
        guard [.top, .topLeft, .topRight, .bottom, .bottomLeft, .bottomRight].contains(gravity) else {
            return atOneEdge.offsetBy(dx: 0, dy: bounds.height / 2 - size.height / 2)
        }
        return atOneEdge.union(atOneEdge.offsetBy(dx: 0, dy: bounds.height - size.height))
    }

    /// Where a shape layer draws its path, which can be anywhere in its points, whatever its size.
    private static func path(of layer: CALayer) -> CGRect {
        guard let shape = layer as? CAShapeLayer, let path = shape.path else { return .null }
        var drawn = (shape.fillColor?.alpha ?? 0) > 0 ? path.boundingBoxOfPath : .null
        if let stroke = shape.strokeColor, stroke.alpha > 0, shape.lineWidth > 0 {
            let outline = path.copy(
                strokingWithWidth: shape.lineWidth,
                lineCap: shape.lineCap == .round ? .round : shape.lineCap == .square ? .square : .butt,
                lineJoin: shape.lineJoin == .round ? .round : shape.lineJoin == .bevel ? .bevel : .miter,
                miterLimit: shape.miterLimit
            )
            drawn = drawn.union(outline.boundingBoxOfPath)
        }
        return drawn
    }

    /// Where the shadow of `layer` falls, in its points: the shape of its `shadowPath`, or else of what it
    /// draws (`drawn`), moved by `shadowOffset` and spread by the blur, which fades out over about twice
    /// `shadowRadius`.
    private static func shadow(of layer: CALayer, casting drawn: CGRect) -> CGRect {
        guard layer.shadowOpacity > 0, let colour = layer.shadowColor, colour.alpha > 0 else { return .null }
        let shape = layer.shadowPath?.boundingBoxOfPath ?? drawn
        guard !shape.isNull else { return .null }
        let blur = 2 * max(layer.shadowRadius, 0)
        return shape.offsetBy(dx: layer.shadowOffset.width, dy: layer.shadowOffset.height).insetBy(dx: -blur, dy: -blur)
    }
}
#endif
