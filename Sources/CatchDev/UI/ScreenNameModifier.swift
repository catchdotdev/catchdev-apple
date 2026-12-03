#if canImport(UIKit)
import SwiftUI
import UIKit

public extension View {
    /// Name the screen this view is on, in feedback reports and in the trail of visited screens.
    ///
    /// ```swift
    /// FightCardView()
    ///     .catchdevScreen("Fight card")
    /// ```
    ///
    /// Put it on the screen's own view, where you would put `navigationTitle`: on each view you
    /// push, on the content of each tab, on what a sheet shows. Around a whole `NavigationStack` it
    /// names the stack's first screen, and around a `TabView` the first screen of the tab that is
    /// selected.
    ///
    /// The name counts for as long as the view is on screen, and can change while it is. Of two
    /// that are nested, the inner one counts; when it goes, the outer one is back. `nil`, and a
    /// name of nothing but whitespace, names nothing. Names longer than 200 characters are cut.
    ///
    /// It adds nothing that can be seen, tapped or read by VoiceOver, and changes no layout.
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
            .background {
                ScreenMarkerView(name: name, depth: depth)
                    .frame(width: 0, height: 0)
                    // Hidden from VoiceOver it would still be an element that a UI test finds.
                    .accessibilityRepresentation { EmptyView() }
            }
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

    func makeUIView(context: Context) -> ScreenMarker { ScreenMarker() }

    func updateUIView(_ marker: ScreenMarker, context: Context) {
        marker.set(name: name, depth: depth)
    }
}

/// The empty view behind `catchdevScreen(_:)`: it is in the window when the view it names is, and
/// from there the responder chain leads to the view controller whose screen that is.
///
/// A plain view, not a view controller. A child view controller would do `viewDidAppear` too, and
/// so turn up as a screen of its own in every other SDK that watches for that; and in the pages of
/// a `TabView` iOS 16 gives one no parent to find the screen by.
final class ScreenMarker: UIView {
    /// Every one there is. Those SwiftUI is done with go by themselves.
    private static let all = NSHashTable<ScreenMarker>.weakObjects()

    private var given: ScreenName.Given?
    private var name: String?
    private var depth = 0

    init() {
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

    /// The name `catchdevScreen` gives a screen: the innermost one's that isn't hidden on it. Two
    /// beside each other are a switcher halfway through its animation: there the newest counts.
    static func name(of screen: UIViewController) -> ScreenName.Given? {
        let holders = screen.cdv_holders
        return all.allObjects
            .filter { marker in marker.given != nil && holders.contains { $0 === marker.screen } }
            .max { ($0.depth, $0.given?.order ?? 0) < ($1.depth, $1.given?.order ?? 0) }?
            .given
    }

    /// The screen this names. None while it is hidden there. Whether the screen itself can be seen
    /// makes no difference: one that is fading in, or has just gone, has its name.
    private var screen: UIViewController? {
        let screen = sequence(first: self as UIResponder, next: { $0.next })
            .lazy.compactMap { $0 as? UIViewController }.first?
            .cdv_screen
        guard let view = screen?.viewIfLoaded, cdv_isShown(in: view) else { return nil }
        return screen
    }
}
#endif
