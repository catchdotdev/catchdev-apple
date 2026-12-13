#if canImport(UIKit)
import UIKit

/// The "Shake to Report" hint: a small pill with a phone that shakes and those words. One
/// button, to VoiceOver and to a finger: a tap opens the reporter.
final class ShakeHintView: UIControl {
    static let height: CGFloat = 40
    static let text = "Shake to Report"

    private let icon = UIImageView()
    private let label = UILabel()
    private var cornerRadius = CGFloat(ShakeHintConfig.defaultCornerRadius)

    init(config: ShakeHintConfig) {
        super.init(frame: .zero)

        // A phone with waves on both sides: in SF Symbols since iOS 13.
        icon.image = UIImage(
            systemName: "iphone.radiowaves.left.and.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        )
        icon.contentMode = .center
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        // Like the reporter's other words, in English and at a fixed size.
        label.text = Self.text
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 7
        // The control takes the touch, wherever on the pill it lands.
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = Self.text
        accessibilityIdentifier = CatchDevReporterAccessibility.shakeHint

        apply(config)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The look the dashboard set. A colour it left out is the SDK's own, the one the dashboard's
    /// preview draws: #18181B under #FAFAFA in light mode, and the two the other way round in dark
    /// mode. The icon is always in the colour of the words.
    func apply(_ config: ShakeHintConfig) {
        backgroundColor = config.backgroundColor.flatMap(Self.color) ?? Self.defaultBackground
        let foreground = config.textColor.flatMap(Self.color) ?? Self.defaultForeground
        label.textColor = foreground
        icon.tintColor = foreground
        cornerRadius = CGFloat(config.cornerRadius)
        setNeedsLayout()
    }

    static let defaultBackground = dynamic(light: "#18181B", dark: "#FAFAFA")
    static let defaultForeground = dynamic(light: "#FAFAFA", dark: "#18181B")

    private static func dynamic(light: String, dark: String) -> UIColor {
        UIColor { traits in color(traits.userInterfaceStyle == .dark ? dark : light) ?? .black }
    }

    /// The colour the words and the icon are drawn in, for tests.
    var foregroundColor: UIColor { label.textColor }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Never rounder than a capsule (20 points, half the height): past that the shape breaks.
        layer.cornerRadius = min(cornerRadius, bounds.height / 2)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    /// Shake the phone in the icon, once and briefly.
    func wiggle() {
        let shake = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        shake.values = [0, -0.26, 0.26, -0.2, 0.2, -0.1, 0]
        shake.duration = 0.7
        shake.beginTime = CACurrentMediaTime() + 0.45
        icon.layer.add(shake, forKey: "catchdev.shake")
    }

    static func color(_ hex: String) -> UIColor? {
        guard let parts = ShakeHintConfig.components(of: hex) else { return nil }
        return UIColor(
            red: CGFloat(parts.red) / 255, green: CGFloat(parts.green) / 255, blue: CGFloat(parts.blue) / 255,
            alpha: 1
        )
    }
}

/// Puts the hint on screen and takes it off again. Main thread only.
///
/// **The hint is a subview of the app's key window, not a window of its own.** A window over the
/// app, as the Stop control of a recording has, can be asked by UIKit for the status bar's look
/// and for the rotations allowed, in place of the app's own screen, and it can become the key
/// window. A subview can do none of that: it takes the touches inside its own frame and no
/// others, moves no first responder, and turns with the window it is in. What it costs is that
/// the hint is part of the window a screenshot is taken of, so it is taken off, at once, before
/// the reporter captures the screen (``removeNow()``).
final class ShakeHintPresenter {
    static let shared = ShakeHintPresenter()

    /// The space between the hint and the edges of the safe area.
    static let margin: CGFloat = 16
    /// How long the hint stays once it is in. Tests shorten it.
    var stay: TimeInterval = 4
    static let slide: TimeInterval = 0.35

    /// For tests: Reduce Motion, whatever the device's setting.
    var reducesMotion: Bool?

    private(set) weak var view: ShakeHintView?
    /// Counts the hints shown, so that the timer of one that is gone removes no later one.
    private var shows = 0
    private var onTap: (() -> Void)?

    var isShowing: Bool { view?.superview != nil }

    /// The window the hint goes in: the key window of the scene in front, on an iPad with
    /// several scenes too. `nil` while the app isn't active.
    static func hostWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows.first { $0.isKeyWindow && !$0.isHidden }
    }

    /// Slide the hint in at the bottom trailing corner of `window` (fade it in with Reduce
    /// Motion), and take it out again after ``stay``. A tap takes it off and calls `onTap`.
    func show(_ config: ShakeHintConfig, in window: UIWindow, onTap: @escaping () -> Void) {
        removeNow()
        let hint = ShakeHintView(config: config)
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        window.addSubview(hint)
        NSLayoutConstraint.activate([
            hint.trailingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -Self.margin),
            hint.bottomAnchor.constraint(
                equalTo: window.bottomAnchor, constant: -(Self.bottomInset(in: window) + Self.margin)
            ),
            hint.leadingAnchor.constraint(
                greaterThanOrEqualTo: window.safeAreaLayoutGuide.leadingAnchor, constant: Self.margin
            ),
        ])
        window.layoutIfNeeded()
        view = hint
        self.onTap = onTap
        shows += 1
        let show = shows

        let fades = reducesMotion ?? UIAccessibility.isReduceMotionEnabled
        if fades {
            hint.alpha = 0
        } else {
            hint.transform = Self.offScreen(hint, in: window)
            hint.wiggle()
        }
        UIView.animate(
            withDuration: Self.slide, delay: 0, options: [.curveEaseOut, .allowUserInteraction],
            animations: {
                hint.alpha = 1
                hint.transform = .identity
            }
        )
        UIAccessibility.post(notification: .announcement, argument: ShakeHintView.text)

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slide + stay) { [weak self, weak hint, weak window] in
            guard let self, let hint, self.shows == show, hint.superview != nil else { return }
            UIView.animate(
                withDuration: Self.slide, delay: 0, options: [.curveEaseIn, .allowUserInteraction],
                animations: {
                    if fades {
                        hint.alpha = 0
                    } else if let window {
                        hint.transform = Self.offScreen(hint, in: window)
                    }
                },
                completion: { _ in
                    if self.shows == show { self.removeNow() }
                }
            )
        }
    }

    /// Take the hint off at once, with no animation: the next frame of the screen is without it.
    func removeNow() {
        onTap = nil
        guard let view else { return }
        view.layer.removeAllAnimations()
        view.removeFromSuperview()
        self.view = nil
    }

    @objc private func tapped() {
        let onTap = self.onTap
        removeNow()
        onTap?()
    }

    /// How far to move the hint so that it is past the trailing edge of the window, in either
    /// reading direction.
    private static func offScreen(_ hint: UIView, in window: UIWindow) -> CGAffineTransform {
        let leftToRight = window.effectiveUserInterfaceLayoutDirection == .leftToRight
        let distance = leftToRight ? window.bounds.maxX - hint.frame.minX : -hint.frame.maxX
        return CGAffineTransform(translationX: distance, y: 0)
    }

    /// The space to leave under the hint: the window's safe area, or more where the screen that
    /// is showing keeps its own bar there (a tab bar, a toolbar), so that the hint lies over none
    /// of the app's buttons. Measured as the hint appears; never more than a third of the window.
    private static func bottomInset(in window: UIWindow) -> CGFloat {
        var inset = window.safeAreaInsets.bottom
        if let screen = UIApplication.cdv_showingScreen(), let view = screen.viewIfLoaded, view.window === window {
            let safe = view.convert(view.safeAreaLayoutGuide.layoutFrame, to: window)
            inset = max(inset, window.bounds.maxY - safe.maxY)
        }
        return min(inset, window.bounds.height / 3)
    }
}
#endif
