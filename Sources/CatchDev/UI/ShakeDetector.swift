#if canImport(UIKit)
import UIKit

/// Detects a device shake anywhere in the host app by swizzling
/// `UIWindow.motionEnded(_:with:)`. Installed once from ``CatchDev/start(apiKey:)``.
@_spi(CatchDevTesting)
public final class ShakeDetector {
    @_spi(CatchDevTesting)
    public static let shared = ShakeDetector()

    /// Set from whatever thread the app calls `start` or `isShakeToReportEnabled` on, and read
    /// on the main thread at every shake.
    @_spi(CatchDevTesting)
    public var isEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return enabled }
        set { lock.lock(); defer { lock.unlock() }; enabled = newValue }
    }

    private let lock = NSLock()
    private var enabled = true
    @_spi(CatchDevTesting)
    public var onShake: (() -> Void)?

    private var installed = false
    private init() {}

    @_spi(CatchDevTesting)
    public func install() {
        guard !installed else { return }
        installed = true
        UIWindow.cdv_installShakeSwizzle()
    }

    @_spi(CatchDevTesting)
    public func handleShake() {
        guard isEnabled else { return }
        onShake?()
    }
}

private extension UIWindow {
    /// Gives `UIWindow` a `motionEnded` that tells the detector of a shake and then calls
    /// what `UIWindow` had before, under that method's own name. Only `UIWindow` changes.
    ///
    /// The name matters. `UIWindow` inherits `motionEnded` from `UIResponder`, and that
    /// implementation hands the call on to the next responder by the selector it was itself
    /// called with. Exchanged with a method of ours and reached as `cdv_motionEnded(_:with:)`,
    /// it passed that name on to the window scene, which has no such method: every shake
    /// ended the host app with "unrecognized selector", shake-to-report on or off.
    static func cdv_installShakeSwizzle() {
        let selector = #selector(UIResponder.motionEnded(_:with:))
        guard let method = class_getInstanceMethod(UIWindow.self, selector) else { return }
        typealias MotionEnded = @convention(c) (UIWindow, Selector, UIEvent.EventSubtype, UIEvent?) -> Void
        // What a window runs today: its own implementation, or the one it inherits.
        let original = unsafeBitCast(method_getImplementation(method), to: MotionEnded.self)
        let replacement: @convention(block) (UIWindow, UIEvent.EventSubtype, UIEvent?) -> Void = { window, motion, event in
            if motion == .motionShake {
                ShakeDetector.shared.handleShake()
            }
            original(window, selector, motion, event)
        }
        // Adds the method where `UIWindow` only inherited one, replaces it where it had its own.
        class_replaceMethod(
            UIWindow.self,
            selector,
            imp_implementationWithBlock(replacement),
            method_getTypeEncoding(method)
        )
    }
}
#endif
