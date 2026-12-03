#if canImport(UIKit)
import UIKit

/// Records the screens a user visits by swizzling `UIViewController.viewDidAppear(_:)`.
/// Installed once from ``CatchDev/start(apiKey:)``. Container controllers and the SDK's
/// own reporter are filtered out, so the trail reflects host content screens only.
@_spi(CatchDevTesting)
public final class ViewControllerTracker {
    @_spi(CatchDevTesting)
    public static let shared = ViewControllerTracker()

    /// Invoked on the main thread when a non-ignored content controller appears.
    @_spi(CatchDevTesting)
    public var onAppear: ((UIViewController) -> Void)?

    private var installed = false
    private init() {}

    @_spi(CatchDevTesting)
    public func install() {
        guard !installed else { return }
        installed = true
        UIViewController.cdv_installAppearSwizzle()
    }

    @_spi(CatchDevTesting)
    public func handleAppear(_ viewController: UIViewController) {
        guard !Self.isIgnored(viewController) else { return }
        onAppear?(viewController)
    }

    /// Container controllers forward to a content child that fires its own
    /// `viewDidAppear`, so recording them would double-count; the SDK's own screens (every
    /// view controller it defines, the Area picker included) must never appear in its own
    /// trail; and framework-internal controllers (the keyboard's
    /// `UIPredictionViewController`, input/host windows, system alerts) are noise — the
    /// trail should reflect the host app's own screens.
    private static func isIgnored(_ viewController: UIViewController) -> Bool {
        viewController.cdv_isContainer || isOwn(viewController) || isSystemController(viewController)
    }

    /// One of the SDK's own screens.
    static func isOwn(_ viewController: UIViewController) -> Bool {
        viewController is ReporterViewController
            || viewController is ReporterContainer
            || viewController is AnnotateViewController
            || viewController is AreaPickerSheetViewController
    }

    /// Whether one that appeared is a screen, as far as what is around it tells. (It does a turn
    /// later than the view controller appears.) Any of the app's own is, as it always was, but one.
    static func isScreen(_ viewController: UIViewController) -> Bool {
        guard let host = viewController as? SwiftUIHost, host.cdv_isSwiftUIs else {
            // Inside a SwiftUI screen, one with nothing to see is how code reaches UIKit from there.
            return !(viewController.cdv_screen is SwiftUIHost && viewController.viewIfLoaded?.bounds.isEmpty == true)
        }
        // One of SwiftUI's is, as a page, as the window's root, or presented. Not as a part of a
        // screen (in a view controller of the app's, or in a cell), and not while it only holds
        // the container that shows the screen: a `NavigationStack`, a `TabView`.
        return host.cdv_isVisible && host.cdv_screen === host
            && !host.children.contains { $0.cdv_isContainer && $0.cdv_isVisible }
            && (host.parent != nil || host.presentingViewController != nil
                || host.viewIfLoaded?.window?.rootViewController === host)
    }

    /// True for controllers whose class is defined in UIKit itself or another OS bundle —
    /// i.e. not authored by the host app or an embedded framework.
    static func isSystemController(_ viewController: UIViewController) -> Bool {
        // SwiftUI's hosting controllers hold the app's views, so they count as the app's.
        if let host = viewController as? SwiftUIHost, host.cdv_isSwiftUIs { return false }
        let bundle = Bundle(for: type(of: viewController))
        if bundle == Bundle(for: UIViewController.self) { return true } // UIKitCore
        let path = bundle.bundlePath
        // The Simulator has a system of its own, which can be anywhere: iOS 27's is in /var/run.
        return path.contains("/System/Library/")
            || path.hasPrefix("/System/") || path.hasPrefix("/Library/") || path.hasPrefix("/usr/")
    }
}

private extension UIViewController {
    /// Canonical "add-or-exchange" swizzle so the original `viewDidAppear` behaviour is
    /// preserved (mirrors `UIWindow.cdv_installShakeSwizzle`).
    static func cdv_installAppearSwizzle() {
        let originalSelector = #selector(UIViewController.viewDidAppear(_:))
        let swizzledSelector = #selector(UIViewController.cdv_viewDidAppear(_:))
        guard
            let originalMethod = class_getInstanceMethod(UIViewController.self, originalSelector),
            let swizzledMethod = class_getInstanceMethod(UIViewController.self, swizzledSelector)
        else { return }

        let didAddMethod = class_addMethod(
            UIViewController.self,
            originalSelector,
            method_getImplementation(swizzledMethod),
            method_getTypeEncoding(swizzledMethod)
        )
        if didAddMethod {
            class_replaceMethod(
                UIViewController.self,
                swizzledSelector,
                method_getImplementation(originalMethod),
                method_getTypeEncoding(originalMethod)
            )
        } else {
            method_exchangeImplementations(originalMethod, swizzledMethod)
        }
    }

    @objc func cdv_viewDidAppear(_ animated: Bool) {
        ViewControllerTracker.shared.handleAppear(self)
        // After swizzling, this selector points at the original implementation.
        cdv_viewDidAppear(animated)
    }
}
#endif
