#if canImport(UIKit)
import SwiftUI
import UIKit

public extension View {
    /// Name the screen this view is on, in feedback reports and in the trail of visited screens.
    ///
    /// ```swift
    /// CafeView(cafe: cafe)
    ///     .catchdevScreen("Cafe")
    /// ```
    ///
    /// Put it on the screen's own view, where you would put `navigationTitle`: on each view you
    /// push, on the content of each tab, on what a sheet shows. Around a whole `NavigationStack` it
    /// names the stack's first screen, and around a `TabView` the first screen of the tab that is
    /// selected. What you lay over a whole stack is on none of its pages: it names the first screen at
    /// most, never one that was pushed.
    ///
    /// The name counts for as long as the view shows on its screen, and can change while it does. Put
    /// it on the whole screen, not on a part that can scroll away: the name goes when the part does.
    /// Of two that are nested, the inner one counts; when it goes, the outer one is back. `nil`, and a
    /// name of nothing but whitespace, names nothing. Names longer than 200 characters are cut.
    ///
    /// What stays there while it doesn't show keeps its name, and can give it to the screen that does
    /// show: a side menu or a panel that is closed (moved out, transparent, empty or behind the page), and
    /// tabs of your own that you keep behind each other. Let the name come and go:
    /// `.catchdevScreen(isMenuOpen ? "Menu" : nil)`.
    ///
    /// The modifier adds nothing that can be seen, tapped or read by VoiceOver, and changes no layout.
    /// Outside SwiftUI, use ``CatchDev/setScreen(_:)``.
    func catchdevScreen(_ name: String?) -> some View {
        modifier(ScreenNameModifier(name: name))
    }
}

private struct ScreenNameModifier: ViewModifier {
    let name: String?
    @Environment(\.catchdevScreenDepth) private var depth

    func body(content: Content) -> some View {
        content
            .environment(\.catchdevScreenDepth, depth + 1)
            .background { NamedArea(name: name, depth: depth) }
    }
}

/// As large as the view that is named, with a marker where that begins, and its other corner where it ends.
///
/// The object that the two meet by is a `@StateObject` of this view, so that each named view has its own.
/// One `catchdevScreen` on a `Group` or a `ForEach` names every view in there, and those would share an
/// object that is the modifier's, or that a `@State` starts with.
private struct NamedArea: View {
    let name: String?
    let depth: Int
    @StateObject private var corner = OtherCorner()

    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) { ScreenMarkerView(name: name, depth: depth, corner: corner).withNothingToSee() }
            .overlay(alignment: .bottomTrailing) { OtherCornerView(corner: corner).withNothingToSee() }
    }
}

extension UIViewRepresentable {
    /// A marker of `catchdevScreen` or `catchdevMask`: no size, and nothing for VoiceOver.
    func withNothingToSee() -> some View {
        frame(width: 0, height: 0)
            // Hidden from VoiceOver it would still be an element that a UI test finds.
            .accessibilityRepresentation { EmptyView() }
    }
}

/// How many `catchdevScreen` a view is inside of: what tells the inner one of two from the outer.
private struct ScreenDepthKey: EnvironmentKey {
    static let defaultValue = 0
}

private extension EnvironmentValues {
    var catchdevScreenDepth: Int {
        get { self[ScreenDepthKey.self] }
        set { self[ScreenDepthKey.self] = newValue }
    }
}

private struct ScreenMarkerView: UIViewRepresentable {
    let name: String?
    let depth: Int
    let corner: OtherCorner

    func makeUIView(context: Context) -> ScreenMarker { ScreenMarker(corner: corner) }

    func updateUIView(_ marker: ScreenMarker, context: Context) {
        marker.set(name: name, depth: depth)
    }
}

/// Where the view that a marker names ends. The marker is where it begins.
final class OtherCorner: ObservableObject {
    weak var view: UIView?

    /// The view from `marker` to this corner, in the marker's points. One whose size is no number, or
    /// has no end, has none.
    ///
    /// `shown`: as the screen shows the two corners, in the points of the marker's presentation layer.
    /// While an animation moves or resizes the view, that is elsewhere, or of another size.
    func area(from marker: UIView, shown: Bool = false) -> CGRect {
        guard let other = view, other.window === marker.window else { return .null }
        var end = marker.convert(CGPoint.zero, from: other)
        if shown {
            guard let start = marker.layer.presentation(), let otherShown = other.layer.presentation() else { return .null }
            end = start.convert(CGPoint.zero, from: otherShown)
        }
        guard end.x.isFinite, end.y.isFinite else { return .null }
        return CGRect(x: min(0, end.x), y: min(0, end.y), width: abs(end.x), height: abs(end.y))
    }
}

struct OtherCornerView: UIViewRepresentable {
    let corner: OtherCorner

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        corner.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// The empty view behind `catchdevScreen(_:)`: it is in the window when the view it names is, and
/// from there the responder chain leads to the view controller whose screen that is.
///
/// A plain view, not a view controller. A child view controller would do `viewDidAppear` too, and
/// so turn up as a screen of its own in every other SDK that watches for that; and in the pages of
/// a `TabView` iOS 16 gives one no parent to find the screen by.
///
/// And with no size. Where SwiftUI draws by itself (`ImageRenderer`, `drawingGroup`) it puts a
/// yellow placeholder in the place of a UIKit view. So there are two, in opposite corners of the view
/// that is named. (Not a `GeometryReader`: in a view whose size or place is infinite or no number it ends
/// the app. SwiftUI puts up with that otherwise, and it happens: 0 / 0 in an `aspectRatio`, until a
/// picture has loaded.)
final class ScreenMarker: UIView {
    /// Every one there is. Those SwiftUI is done with go by themselves.
    private static let all = NSHashTable<ScreenMarker>.weakObjects()

    private(set) var given: ScreenName.Given?
    private var name: String?
    private var depth = 0
    private let corner: OtherCorner

    fileprivate init(corner: OtherCorner) {
        self.corner = corner
        super.init(frame: .zero)
        Self.all.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// SwiftUI sends the same name again and again. Only a new one counts as set now.
    func set(name: String?, depth: Int) {
        self.depth = depth
        guard name != self.name else { return }
        self.name = name
        given = ScreenName.Given(name)
        CatchDev.shared.screenNameChanged(by: self)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        CatchDev.shared.screenNameChanged(by: self)
    }

    /// The name `catchdevScreen` gives a screen: the innermost one's, of those that can be seen on
    /// it. Two beside each other are a switcher halfway through its animation: there the newest counts.
    static func name(of screen: UIViewController) -> ScreenName.Given? {
        let holders = screen.cdv_holders
        return all.allObjects
            .filter { marker in
                marker.given != nil && marker.counts(on: screen) && holders.contains { $0 === marker.screen }
            }
            .map { (rank: ($0.showsOnItsScreen ? 1 : 0, $0.depth, $0.given?.order ?? 0), given: $0.given) }
            .max { $0.rank < $1.rank }?
            .given
    }

    /// A page can have no size until it has loaded, and has its name all the same. What lies beside a
    /// whole stack and has no size is closed.
    private func counts(on screen: UIViewController) -> Bool {
        showsOnItsScreen || named.isEmpty && self.screen === screen
    }

    /// Whether the user can see the view this names.
    var isSeen: Bool { showsOnItsScreen && screen?.cdv_isVisible == true }

    private var showsOnItsScreen: Bool {
        guard let view = screen?.viewIfLoaded else { return false }
        return cdv_shows(named, in: view)
    }

    /// The view this names, from this corner of it to the other one.
    private var named: CGRect { corner.area(from: self) }

    /// The screen this names. None while it is hidden there. Whether the screen itself can be seen
    /// makes no difference: one that is fading in, or has just gone, has its name.
    private var screen: UIViewController? {
        let screen = sequence(first: self as UIResponder, next: { $0.next })
            .lazy.compactMap { $0 as? UIViewController }.first?
            .cdv_screen
        guard let view = screen?.viewIfLoaded, cdv_isUnhidden(in: view) else { return nil }
        return screen
    }
}
#endif
