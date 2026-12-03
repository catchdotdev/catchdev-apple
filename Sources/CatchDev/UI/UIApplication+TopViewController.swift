#if canImport(UIKit)
import UIKit

extension UIApplication {
    /// The top-most presented view controller in the active foreground scene,
    /// used as the presenter for the feedback reporter.
    @_spi(CatchDevTesting)
    public static func cdv_topViewController() -> UIViewController? {
        cdv_topViewController(from: cdv_rootViewController())
    }

    private static func cdv_rootViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windowScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let keyWindow = windowScene?.windows.first { $0.isKeyWindow } ?? windowScene?.windows.first
        return keyWindow?.rootViewController
    }

    /// Walk down from `root` to the visible content controller, fully descending through
    /// nested containers (e.g. a tab bar whose selected tab is a navigation stack). Split
    /// out from window discovery so the unwrap logic is deterministically unit-testable.
    @_spi(CatchDevTesting)
    public static func cdv_topViewController(from root: UIViewController?) -> UIViewController? {
        var top = root
        // Cap the descent: each step moves to a distinct child in any real (acyclic) UIKit
        // hierarchy, but a misbehaving custom container could otherwise spin forever.
        var remaining = 100
        while let current = top, remaining > 0 {
            remaining -= 1
            // Stop at a presentation that is mid-dismissal: the controller above it is on
            // its way out and presenting from it would be rejected by UIKit.
            if let presented = current.presentedViewController, !presented.isBeingDismissed {
                top = presented
            } else if let navigation = current as? UINavigationController,
                      let visible = navigation.visibleViewController {
                top = visible
            } else if let tab = current as? UITabBarController,
                      let selected = tab.selectedViewController {
                top = selected
            } else {
                break
            }
        }
        return top
    }

    /// The screen that is showing, for its name. That is not always where the reporter is
    /// presented from: this looks past what lies over a screen without being one (an alert, a
    /// search field, the reporter itself), and into the containers inside a view controller. SwiftUI
    /// puts them there for a `NavigationStack`, a `TabView` or a `NavigationSplitView`, and an app may
    /// have a view controller of its own around everything, for a menu or a player.
    @_spi(CatchDevTesting)
    public static func cdv_showingScreen() -> UIViewController? {
        cdv_showingScreen(in: cdv_rootViewController())
    }

    @_spi(CatchDevTesting)
    public static func cdv_showingScreen(in viewController: UIViewController?) -> UIViewController? {
        cdv_showingScreen(in: viewController, remaining: 100)
    }

    private static func cdv_showingScreen(in viewController: UIViewController?, remaining: Int) -> UIViewController? {
        guard let viewController, remaining > 0, !viewController.cdv_isOverlay else { return nil }
        if let presented = viewController.presentedViewController, !presented.isBeingDismissed,
           let screen = cdv_showingScreen(in: presented, remaining: remaining - 1) {
            return screen
        }
        if viewController.cdv_isContainer {
            return cdv_showingScreen(in: viewController.cdv_shownPage, remaining: remaining - 1)
        }
        // A child with no container inside is a part of this screen.
        for child in viewController.children.reversed() where child.cdv_isVisible && !child.cdv_isCarousel {
            if let screen = cdv_showingScreen(in: child, remaining: remaining - 1), screen !== child { return screen }
        }
        return viewController
    }
}

extension UIViewController {
    /// A view controller of UIKit's that shows others as its pages. Never a screen itself.
    var cdv_isContainer: Bool {
        self is UINavigationController || self is UITabBarController
            || self is UISplitViewController || self is UIPageViewController
    }

    /// A page view controller inside a screen. Its pages are parts of that screen.
    var cdv_isCarousel: Bool {
        guard self is UIPageViewController, let parent else { return false }
        return !parent.cdv_isContainer
    }

    /// Whether a container in here, however deep, is what shows the screens.
    var cdv_holdsScreens: Bool {
        children.contains { $0.cdv_isVisible && !$0.cdv_isCarousel && ($0.cdv_isContainer || $0.cdv_holdsScreens) }
    }

    /// Something that lies over a screen without being one.
    var cdv_isOverlay: Bool {
        self is UIAlertController || self is UISearchController || self is UIActivityViewController
            || ViewControllerTracker.isOwn(self)
    }

    /// The page a container is showing.
    var cdv_shownPage: UIViewController? {
        switch self {
        case let navigation as UINavigationController:
            return navigation.topViewController
        case let tabs as UITabBarController:
            return tabs.selectedViewController
        case let split as UISplitViewController:
            // The detail column. On a phone the columns are one stack, in whichever of the split
            // view's children is in the window.
            let detail = split.style == .unspecified ? split.viewControllers.last : split.viewController(for: .secondary)
            return ([detail].compactMap { $0 } + split.children.reversed()).first(where: \.cdv_isVisible)
        case let pages as UIPageViewController:
            return pages.viewControllers?.first
        default:
            return nil
        }
    }

    /// The screen this view controller is, or is a part of: a container's page, a presented view
    /// controller or the window's root.
    var cdv_screen: UIViewController {
        var screen = self
        while let parent = screen.parent, !parent.cdv_isContainer || parent.cdv_isCarousel { screen = parent }
        return screen
    }

    /// The view controllers that a name can be put on to name this screen: itself, and those that
    /// it is the first thing in. A page pushed on a navigation controller is another screen than
    /// the one it was pushed from, so the way up ends there. None for a part of a screen.
    var cdv_holders: [UIViewController] {
        guard cdv_screen === self else { return [] }
        var holders = [self]
        while let last = holders.last, let parent = last.parent {
            if let navigation = parent as? UINavigationController, navigation.viewControllers.first !== last { break }
            holders.append(parent)
        }
        return holders
    }

    var cdv_isVisible: Bool { viewIfLoaded?.cdv_isVisible ?? false }
}

extension UIView {
    /// In a window, and not hidden. SwiftUI leaves a view with `opacity(0)` in the window, and so
    /// the pages next to the one that a paged `TabView` shows.
    var cdv_isVisible: Bool { window.map(cdv_isShown(in:)) ?? false }

    /// Inside `ancestor`, with nothing on the way up there hidden or transparent.
    func cdv_isShown(in ancestor: UIView) -> Bool {
        var view = self
        while view !== ancestor {
            guard !view.isHidden, view.alpha > 0.01, let superview = view.superview else { return false }
            view = superview
        }
        return true
    }
}
#endif
