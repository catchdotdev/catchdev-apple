#if canImport(UIKit)
import SwiftUI
import UIKit

/// Adopt this on a `UIViewController` to give the SDK an explicit, stable screen name
/// for breadcrumbs and the current-screen field — useful when a controller's `title` is
/// empty or its class name isn't meaningful. For a name that changes while the screen is up,
/// use ``CatchDev/setScreen(_:)``. In SwiftUI, use `catchdevScreen(_:)`.
///
/// ```swift
/// extension CheckoutViewController: CatchDevScreenNaming {
///     var catchdevScreenName: String? { "Checkout" }
/// }
/// ```
@preconcurrency @MainActor
public protocol CatchDevScreenNaming {
    /// The name to report for this screen, or `nil` to fall back to the default.
    var catchdevScreenName: String? { get }
}

/// What a screen is called: the one answer for the breadcrumb trail and the report's own screen.
/// Main thread only.
@_spi(CatchDevTesting)
public enum ScreenName {
    /// What a SwiftUI screen is called when nothing names it. The name of its class would be the
    /// same for every screen (`NavigationStackHostingController<AnyView>`).
    @_spi(CatchDevTesting)
    public static let unnamedSwiftUIScreen = "Unnamed SwiftUI screen"

    /// The name the app gave the screen (``CatchDev/setScreen(_:)``, `catchdevScreen(_:)`), or
    /// else the automatic one.
    @_spi(CatchDevTesting)
    public static func resolve(_ viewController: UIViewController) -> String {
        given(to: viewController)?.name ?? automatic(viewController)
    }

    /// The name for a report opened over `presenter`. In a SwiftUI app that is the window's hosting
    /// controller on every screen, so the report is named after the screen showing inside it (but
    /// not after a page of the system's, such as a photo picker's). So it is when the app gave that
    /// screen a name. Otherwise the name is the presenter's.
    @_spi(CatchDevTesting)
    public static func forReport(over presenter: UIViewController) -> String {
        guard let screen = UIApplication.cdv_showingScreen() else { return resolve(presenter) }
        let isInSwiftUI = screen is SwiftUIHost
            || presenter is SwiftUIHost && !ViewControllerTracker.isSystemController(screen)
        return resolve(isInSwiftUI || given(to: screen) != nil ? screen : presenter)
    }

    // MARK: - The name the app gave

    /// A name the app gave a screen. Of two, the newest counts.
    final class Given {
        private static var count = 0

        let name: String
        let order: Int

        /// `nil` for no name, and for one of nothing but whitespace.
        init?(_ name: String?) {
            guard let name = ScreenName.notBlank(name)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            self.name = FeedbackReport.capped(name, to: Breadcrumb.maxScreenLength)
            Self.count += 1
            order = Self.count
        }
    }

    private static var givenKey: UInt8 = 0

    /// Name a screen, until it is named again. `nil` takes the name away.
    static func give(_ name: String?, to viewController: UIViewController) {
        objc_setAssociatedObject(viewController, &givenKey, Given(name), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// The name `setScreen` gave the screen, or the one of the `catchdevScreen` on it: whichever
    /// was set last.
    static func given(to viewController: UIViewController) -> Given? {
        let set = objc_getAssociatedObject(viewController, &givenKey) as? Given
        let marked = ScreenMarker.name(of: viewController)
        return [set, marked].compactMap { $0 }.max { $0.order < $1.order }
    }

    // MARK: - The automatic name

    /// In this order: ``CatchDevScreenNaming``, `title`, the title in the navigation bar (which is
    /// where SwiftUI's `navigationTitle` ends up), for a SwiftUI screen its own name (below), and
    /// the class name. A blank name is passed over.
    private static func automatic(_ viewController: UIViewController) -> String {
        if let title = ownTitle(of: viewController) { return title }
        let className = String(describing: type(of: viewController))
        guard let host = viewController as? SwiftUIHost else { return className }
        // A hosting controller class of the app's own says something, unless it is a generic one.
        if !host.cdv_isSwiftUIs, !className.contains("<") { return className }
        return viewName(in: contentType(of: host)) ?? nameAround(viewController) ?? unnamedSwiftUIScreen
    }

    private static func ownTitle(of viewController: UIViewController) -> String? {
        if let custom = notBlank((viewController as? CatchDevScreenNaming)?.catchdevScreenName) { return custom }
        if let title = notBlank(viewController.title) { return title }
        // Only for a page of a navigation controller: asking any other view controller for its
        // navigation item makes one. (From iOS 18, the item gives a title of nothing but spaces
        // back in quotation marks.)
        guard viewController.parent is UINavigationController, let title = viewController.navigationItem.title,
              notBlank(title.trimmingCharacters(in: .punctuationCharacters)) != nil else { return nil }
        return title
    }

    /// The type to find the app's own view in. SwiftUI puts what a window, a sheet or a page of a
    /// `NavigationStack` shows in an `AnyView`, whose type says nothing, but what that holds has one
    /// that does.
    private static func contentType(of host: SwiftUIHost) -> Any.Type {
        var view = host.cdv_rootView
        while let modified = view as? ModifiedView { view = modified.cdv_content }
        guard view is AnyView, let held = Mirror(reflecting: view).children.first?.value else {
            return type(of: host.cdv_rootView)
        }
        return type(of: held)
    }

    /// The app's own view in the type a hosting controller was made with: `HomeView` in
    /// `ModifiedContent<LazyView<HomeView>, RootModifier>`. What SwiftUI wraps around a view names
    /// that view first, so it is the first type that isn't SwiftUI's, going in. `nil` when there is
    /// none (`AnyView`), and inside the few types that name something else first.
    static func viewName(in contentType: Any.Type) -> String? {
        // A private type is written `Module.(unknown context at $1dadfdcfc).Name`. A page pushed for a
        // value is a `ParameterizedLazyView<Fight, FightView>` from iOS 17 on, the value's type first.
        let text = String(reflecting: contentType)
            .replacingOccurrences(of: #"\(unknown context at \$[0-9a-f]+\)\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"SwiftUI\.ParameterizedLazyView<[\w.<>]+, "#, with: "", options: .regularExpression)
        for type in text.prefix(while: { !",>)}".contains($0) }).split(whereSeparator: { "<({".contains($0) }) {
            if namesSomethingElseFirst.contains(String(type)) { return nil }
            let path = type.split(separator: ".")
            if path.count > 1, !["Swift", "SwiftUI", "SwiftUICore"].contains(path[0]) {
                return path.dropFirst().joined(separator: ".")
            }
        }
        return nil
    }

    /// An `if` or a `switch` names its first branch and a `NavigationSplitView` its sidebar, which may
    /// not be what shows. `onReceive` names what it listens to, and the others the app's data.
    private static let namesSomethingElseFirst: Set = [
        "SwiftUI._ConditionalContent", "SwiftUI.NavigationSplitView", "SwiftUI.SubscriptionView",
        "SwiftUI.ForEach", "SwiftUI.List", "SwiftUI.NavigationStack", "SwiftUI.TabView",
    ]

    /// The first page of a `NavigationStack` doesn't tell its view, and neither does that of a tab.
    /// It is called by what it is in: by the app's view around the stack, or else by the tab's label.
    /// (A page with an inspector is inside another one too, which has its title.)
    private static func nameAround(_ page: UIViewController) -> String? {
        for holder in page.cdv_holders {
            if holder.parent is UITabBarController { return notBlank(holder.tabBarItem.title) }
            guard let parent = holder.parent else { break }
            if let title = ownTitle(of: parent) { return title }
            if let host = parent as? SwiftUIHost, let name = viewName(in: contentType(of: host)) { return name }
        }
        return nil
    }

    private static func notBlank(_ name: String?) -> String? {
        guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }
}

/// Every `UIHostingController`, whatever it hosts, SwiftUI's own subclasses included. The class is
/// generic, so without this there is nothing to write after `is`.
protocol SwiftUIHost: UIViewController {
    var cdv_rootView: Any { get }
}

extension UIHostingController: SwiftUIHost {
    var cdv_rootView: Any { rootView }
}

private protocol ModifiedView {
    var cdv_content: Any { get }
}

extension ModifiedContent: ModifiedView {
    var cdv_content: Any { content }
}

extension SwiftUIHost {
    /// Of one of SwiftUI's classes, `UIHostingController` itself included, and not one of the app's.
    /// (By its module: the bundle of a generic class says nothing reliable.)
    var cdv_isSwiftUIs: Bool {
        ["SwiftUI", "SwiftUICore"].contains(String(reflecting: type(of: self)).prefix { $0 != "." })
    }
}
#endif
