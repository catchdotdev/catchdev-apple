#if canImport(UIKit)
import UIKit

/// The "Shake to Report" hint: a small square tile, a phone that shakes above those words on two
/// lines. A notice and nothing more: it takes no touch, and every touch on it goes to the app
/// under it. VoiceOver reads it as text.
final class ShakeHintView: UIView {
    /// The tile's width. Its height is what the icon and the two lines need: about as much at the
    /// default text size.
    static let width: CGFloat = 72
    static let text = "Shake to Report"
    /// The words as drawn, on two lines.
    static let lines = "Shake to\nReport"

    private let icon = UIImageView()
    private let label = UILabel()
    private var cornerRadius = CGFloat(ShakeHintConfig.defaultCornerRadius)

    /// `textSize`: the person's text size, the app's by default.
    init(config: ShakeHintConfig, textSize: UIContentSizeCategory = UIApplication.shared.preferredContentSizeCategory) {
        super.init(frame: .zero)

        // Both grow with the person's text size, up to a cap, so that at the largest sizes the
        // tile still covers little of the screen: 13 points of text become 16 at most.
        let metrics = UIFontMetrics(forTextStyle: .footnote)
        let traits = UITraitCollection(preferredContentSizeCategory: textSize)

        // A phone with waves on both sides: in SF Symbols since iOS 13.
        icon.image = UIImage(
            systemName: "iphone.radiowaves.left.and.right",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: min(metrics.scaledValue(for: 20, compatibleWith: traits), 25), weight: .medium
            )
        )
        icon.contentMode = .center

        // Like the reporter's other words, in English.
        label.text = Self.lines
        label.font = metrics.scaledFont(
            for: .systemFont(ofSize: 13, weight: .semibold), maximumPointSize: 16, compatibleWith: traits
        )
        label.numberOfLines = 2
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        // A line too long for the tile is drawn a little smaller, and cut with "…" past that.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8

        let column = UIStackView(arrangedSubviews: [icon, label])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 3
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])

        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        // It lies over the app's bottom corner for a few seconds: a tab, a send button. A touch
        // there is the app's.
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = Self.text
        accessibilityIdentifier = CatchDevReporterAccessibility.shakeHint

        apply(config)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The look the dashboard set. With no colours, the hint has the SDK's own, the ones the
    /// dashboard's preview draws: #18181B under #FAFAFA in light mode, and the two the other way
    /// round in dark mode. The two come together: with one alone, both are the SDK's own, so
    /// that the words can always be read. The icon is always in the colour of the words.
    func apply(_ config: ShakeHintConfig) {
        var foreground = Self.defaultForeground
        backgroundColor = Self.defaultBackground
        if let background = config.backgroundColor.flatMap(Self.color), let text = config.textColor.flatMap(Self.color) {
            backgroundColor = background
            foreground = text
        }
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
        // Never rounder than a circle (half the shorter side): past that the shape breaks.
        layer.cornerRadius = min(cornerRadius, min(bounds.width, bounds.height) / 2)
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

    /// Never the view a touch lands in, whatever an app does to it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    /// VoiceOver's double tap on the hint does nothing. Answered `false`, VoiceOver would tap the
    /// hint's centre itself, and that tap would go to the app's view under it: something the
    /// person never heard of.
    override func accessibilityActivate() -> Bool { true }

    /// The layout watcher that came with this hint goes with it, however it leaves its window.
    weak var watcher: UIView?

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil { watcher?.removeFromSuperview() }
    }
}

/// Tells when the window it fills is laid out anew: it turned, or was resized.
private final class ShakeHintLayoutWatcher: UIView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Puts the hint on screen and takes it off again. Main thread only.
///
/// **The hint is a subview of the app's key window, not a window of its own.** A window over the
/// app, as the Stop control of a recording has, can be asked by UIKit for the status bar's look
/// and for the rotations allowed, in place of the app's own screen, and it can become the key
/// window. A subview can do none of that: it takes no touches at all, moves no first responder,
/// and turns with the window it is in. What it costs is that
/// the hint is part of the window a screenshot is taken of, so it is taken off, at once, before
/// the reporter captures the screen (``removeNow()``).
///
/// **It comes only where it can be seen and is nobody's obstacle**: not under a keyboard, not
/// over an alert or a sheet, not under a view or a window that the app put over its screen, not in
/// a window too small for it. And it goes, at once, when a
/// keyboard comes up, the app is left, or the app puts another root in its window.
final class ShakeHintPresenter {
    static let shared = ShakeHintPresenter()

    /// The space between the hint and the edges of the safe area.
    static let margin: CGFloat = 16
    /// How long the hint stays once it is in. Tests shorten it.
    var stay: TimeInterval = 4
    static let slide: TimeInterval = 0.35
    /// How long the hint has to be in, and in sight, before it counts as seen. One that is cut
    /// short before that (the app is left, the reporter opens) was not, and comes again.
    var seenAfter: TimeInterval = 1

    /// For tests: Reduce Motion, whatever the device's setting.
    var reducesMotion: Bool?
    /// Whether the app is in front and taking touches. Tests put their own answer here.
    var appIsActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    private(set) weak var view: ShakeHintView?
    private weak var watcher: ShakeHintLayoutWatcher?
    private var bottom: NSLayoutConstraint?
    /// The root of the window as the hint came.
    private weak var root: UIViewController?
    /// Counts the hints shown, so that the timer of one that is gone removes no later one.
    private var shows = 0
    private var onSeen: (() -> Void)?
    /// Whether a keyboard is on screen, as UIKit last said: the frame it said the keyboard would
    /// end in reaches into the screen. `nil` until a keyboard has come or gone since this
    /// presenter was made: an app can start the SDK while its keyboard is already up, and
    /// nothing says so then.
    private(set) var keyboardIsUp: Bool?

    /// Whether a keyboard, or what an app has in a keyboard's place, covers the bottom of the
    /// screen, as far as can be told.
    ///
    /// The first responder is asked every time, and only asked: nothing of it is changed. One
    /// with an `inputAccessoryView` or an `inputView` of its own has that at the bottom of the
    /// screen, with or without a keyboard: the bar a chat screen docks there comes with no
    /// keyboard notification at all. And until a keyboard has come or gone, text being edited
    /// counts as a keyboard.
    var keyboardIsInTheWay: Bool {
        let responder = Self.firstResponder()
        if responder?.inputAccessoryView != nil || responder?.inputView != nil { return true }
        return keyboardIsUp ?? (responder is UIKeyInput)
    }

    /// The app's first responder. An action sent to no target goes to it, and this one only
    /// notes who got it. A responder that refuses every action (a field for a one-time code that
    /// allows no edit menu) passes the action on to the next one, which is not the first
    /// responder: then the app's windows are searched for it.
    private static func firstResponder() -> UIResponder? {
        FirstResponder.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.catchdevNoteFirstResponder(_:)), to: nil, from: nil, for: nil)
        let found = FirstResponder.found
        FirstResponder.found = nil
        if let found, found.isFirstResponder { return found }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            if let responder = firstResponder(in: window) { return responder }
        }
        return nil
    }

    /// The first responder among `view`, the view controller it is the view of, and what is in it.
    private static func firstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        if let controller = view.next as? UIViewController, controller.isFirstResponder { return controller }
        for subview in view.subviews {
            if let responder = firstResponder(in: subview) { return responder }
        }
        return nil
    }

    private(set) var observers: [NSObjectProtocol] = []
    private let notifications: NotificationCenter

    var isShowing: Bool { view?.superview != nil }

    init(notifications: NotificationCenter = .default) {
        self.notifications = notifications
        let observe = { [weak self] (name: Notification.Name, then: @escaping (ShakeHintPresenter, Notification) -> Void) in
            // `queue: nil`: on the posting thread, which for these is the main thread, and at once.
            let observer = notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                guard let self, Thread.isMainThread else { return }
                then(self, note)
            }
            self?.observers.append(observer)
        }
        // Under a keyboard nobody sees the hint, and beside one it is in the way of typing.
        // UIKit says where the keyboard will end: with a hardware keyboard that is off the
        // screen, and nothing is in the way.
        observe(UIResponder.keyboardWillShowNotification) { presenter, note in
            presenter.keyboardIsUp = Self.keyboardReachesIntoTheScreen(note) ?? true
            if presenter.keyboardIsUp == true { presenter.removeNow() }
        }
        observe(UIResponder.keyboardWillChangeFrameNotification) { presenter, note in
            guard let reaches = Self.keyboardReachesIntoTheScreen(note) else { return }
            // On its way out it is still there: `keyboardDidHide` says when it is gone.
            if reaches {
                presenter.keyboardIsUp = true
                presenter.removeNow()
            }
        }
        observe(UIResponder.keyboardDidHideNotification) { presenter, _ in presenter.keyboardIsUp = false }
        // Left with the hint up, the app would come back with a hint that is about to go.
        observe(UIApplication.didEnterBackgroundNotification) { presenter, _ in presenter.removeNow() }
    }

    deinit {
        observers.forEach(notifications.removeObserver)
    }

    /// Whether the frame a keyboard notification says the keyboard ends in is on the screen.
    /// `nil` when the notification says no frame.
    private static func keyboardReachesIntoTheScreen(_ note: Notification) -> Bool? {
        guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return nil }
        let screen = (note.object as? UIScreen) ?? UIScreen.main
        let onScreen = end.intersection(screen.bounds)
        return !onScreen.isNull && onScreen.height >= 1 && onScreen.width >= 1
    }

    /// The window the hint goes in: the key window, in a scene in front. `nil` while the app
    /// isn't active.
    static func hostWindow() -> UIWindow? {
        hostWindow(among: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map {
            (isActive: $0.activationState == .foregroundActive, windows: $0.windows)
        })
    }

    /// The key window among the windows of the scenes in front. On an iPad two scenes can be in
    /// front side by side, in any order, and only one of them has the key window.
    static func hostWindow(among scenes: [(isActive: Bool, windows: [UIWindow])]) -> UIWindow? {
        for scene in scenes where scene.isActive {
            if let window = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) { return window }
        }
        return nil
    }

    /// Whether the app has something up in `window` that the hint would lie over: an alert, a
    /// sheet, a popover, anything presented that doesn't fill the window, or anything on its way
    /// in or out. The hint is the window's topmost view, so it would sit on the alert, bright
    /// over the dimmed screen, and hide what is under it.
    ///
    /// What is presented, fills the window and hides what is under it is a screen like any
    /// other: some apps present their whole interface over a launch screen. It hides what is
    /// under it when UIKit takes that away (full screen, current context), or when its own
    /// background is opaque, or that of a child screen it shows across the whole of it, as a
    /// navigation controller does (over full screen, over the current context, a transition of
    /// the app's own). A see-through one is a dialog that the app drew itself: the hint would lie on
    /// its buttons, as on an alert's.
    static func hasSomethingUp(in window: UIWindow) -> Bool {
        var top = window.rootViewController
        while let next = top?.presentedViewController {
            if next.isBeingPresented || next.isBeingDismissed { return true }
            top = next
        }
        guard let top, top !== window.rootViewController else { return false }
        guard !(top is UIAlertController), top.isViewLoaded, top.view.window === window else { return true }
        let frame = top.view.convert(top.view.bounds, to: window), all = window.bounds
        let fills = abs(frame.minX - all.minX) < 1 && abs(frame.minY - all.minY) < 1
            && abs(frame.maxX - all.maxX) < 1 && abs(frame.maxY - all.maxY) < 1
        guard fills else { return true }
        let style = top.modalPresentationStyle
        if style == .fullScreen || style == .currentContext { return false }
        return !hidesWhatIsUnder(top)
    }

    /// Whether something of the app's lies over `frame` of `window`, where the hint is: a view it
    /// put in the window over its screens (a loading indicator, a dimming view), or a window of
    /// its own above this one (a cover for privacy as the app is left). The hint would be drawn on
    /// the first, and hidden by the second and counted as seen.
    ///
    /// Such a view or window counts where it shows something or takes a touch (``isInTheWay(_:over:)``).
    /// One that is see-through and lets touches through there is a container that apps keep up for
    /// good (for toasts, a mini player, another SDK's overlay): counted, it would keep the hint away
    /// for every launch.
    static func isCovered(_ frame: CGRect, in window: UIWindow) -> Bool {
        // Views of the window's own over its screens: over the last of its subviews that holds the
        // root's view or a presented screen's. UIKit keeps each in a container of its own there,
        // and leaves the root's in the window, empty, under a screen presented full screen.
        var screens = [window.rootViewController?.viewIfLoaded]
        var next = window.rootViewController?.presentedViewController
        while let controller = next {
            screens.append(controller.viewIfLoaded)
            next = controller.presentedViewController
        }
        let subviews = window.subviews
        let last = subviews.lastIndex { container in screens.contains { $0?.isDescendant(of: container) == true } }
        for view in subviews[(last.map { $0 + 1 } ?? 0)...] where !(view is ShakeHintView) && !(view is ShakeHintLayoutWatcher) {
            if isInTheWay(view, over: window.convert(frame, to: view)) { return true }
        }

        // The app's own windows above this one: at a higher level, or at the same level and in
        // front of it (``WindowOrder``). UIKit's (the keyboard's, which stay in the scene once a
        // keyboard has been up) are its subclasses of `UIWindow`, and are left out.
        guard let scene = window.windowScene else { return false }
        let windows = scene.windows
        let uiKit = Bundle(for: UIWindow.self)
        return windows.contains { other in
            other !== window
                && (other.windowLevel > window.windowLevel
                    || (other.windowLevel == window.windowLevel && WindowOrder.isInFront(other, of: window, among: windows)))
                && (type(of: other) == UIWindow.self || Bundle(for: type(of: other)) != uiKit)
                && isInTheWay(other, over: window.convert(frame, to: other))
        }
    }

    /// Whether `view` takes a touch in the middle of `rect` (in its own coordinates), or draws
    /// something there, itself or in what it holds: a colour, an image or text (which a layer holds
    /// as its contents), a blur, a layer that draws (a shape, a gradient, text) or one an app added.
    static func isInTheWay(_ view: UIView, over rect: CGRect) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        return view.hitTest(CGPoint(x: rect.midX, y: rect.midY), with: nil) != nil || draws(view, over: rect)
    }

    private static func draws(_ view: UIView, over rect: CGRect) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        let inside = view.bounds.intersects(rect)
        if inside, view.layer.contents != nil || view is UIVisualEffectView
            || (view.backgroundColor?.cgColor.alpha ?? 0) > 0.01 || drawsWithLayers(view, over: rect) { return true }
        if view.clipsToBounds, !inside { return false }
        return view.subviews.contains { draws($0, over: view.convert(rect, to: $0)) }
    }

    /// Whether `view` draws with layers rather than as a view: its own layer is a kind that draws
    /// (a shape, a gradient, text), or it holds a layer of the app's (not a subview's) over `rect`.
    /// Only that layer is looked at, not what it holds.
    private static func drawsWithLayers(_ view: UIView, over rect: CGRect) -> Bool {
        let layer = view.layer
        if layer is CAShapeLayer || layer is CAGradientLayer || layer is CATextLayer { return true }
        guard let sublayers = layer.sublayers, sublayers.count > view.subviews.count else { return false }
        let ofSubviews = Set(view.subviews.map { ObjectIdentifier($0.layer) })
        return sublayers.contains { sublayer in
            !ofSubviews.contains(ObjectIdentifier(sublayer)) && !sublayer.isHidden && sublayer.opacity > 0.01
                && drawnArea(of: sublayer).intersects(rect)
        }
    }

    /// Where `layer` draws, in its superlayer: its frame, and for a shape layer the path's too,
    /// with half its line around it. Apps often add a shape layer with no frame at all, and its
    /// path draws outside its empty bounds. One with no path, or neither a fill nor a line, still
    /// draws in its frame what any layer does (a background, contents, a border, a shadow, its
    /// sublayers), and draws nothing without them. One that clips to bounds of no size draws
    /// nothing.
    private static func drawnArea(of layer: CALayer) -> CGRect {
        guard let shape = layer as? CAShapeLayer else { return layer.frame }
        if shape.masksToBounds { return shape.bounds.isEmpty ? .null : layer.frame }
        guard let path = shape.path, shape.fillColor != nil || shape.strokeColor != nil, let superlayer = layer.superlayer else {
            let drawsInItsFrame = shape.backgroundColor != nil || shape.contents != nil
                || shape.sublayers?.isEmpty == false
                || (shape.borderWidth > 0 && shape.borderColor != nil)
                || (shape.shadowOpacity > 0.01 && shape.shadowPath != nil)
            return drawsInItsFrame ? layer.frame : .null
        }
        let line = shape.strokeColor == nil ? 0 : shape.lineWidth / 2
        let drawn = path.boundingBoxOfPath.insetBy(dx: -line, dy: -line)
        return layer.frame.union(layer.convert(drawn, to: superlayer))
    }

    /// Whether `controller`'s screen lets nothing through of what lies under it: its view does
    /// (``hidesWhatIsUnder(_:)``), or the view of a child it shows across the whole of it does, as
    /// a navigation controller's screen does.
    private static func hidesWhatIsUnder(_ controller: UIViewController, depth: Int = 0) -> Bool {
        guard controller.isViewLoaded else { return false }
        let view = controller.view!
        if hidesWhatIsUnder(view) { return true }
        guard depth < 4, view.alpha >= 1 else { return false }
        return controller.children.contains { child in
            guard child.isViewLoaded, !child.view.isHidden, child.view.isDescendant(of: view) else { return false }
            let frame = child.view.convert(child.view.bounds, to: view)
            return frame.insetBy(dx: -1, dy: -1).contains(view.bounds) && hidesWhatIsUnder(child, depth: depth + 1)
        }
    }

    /// Whether `view` lets nothing through of what lies under it: it is not faded, and its
    /// background colour is opaque.
    private static func hidesWhatIsUnder(_ view: UIView) -> Bool {
        guard view.alpha >= 1, let colour = view.backgroundColor else { return false }
        return colour.resolvedColor(with: view.traitCollection).cgColor.alpha >= 1
    }

    /// Slide the hint in at the bottom trailing corner of `window` (fade it in with Reduce
    /// Motion), and take it out again after ``stay``. `onSeen` is called once, when the hint has
    /// been in and in sight for ``seenAfter``.
    ///
    /// Returns `false`, having shown nothing, while the app isn't in front, while a keyboard is
    /// up, while the app has something up that the hint would lie over
    /// (``hasSomethingUp(in:)``) or something over the hint's corner (``isCovered(_:in:)``), and
    /// in a window that has no room for it.
    @discardableResult
    func show(_ config: ShakeHintConfig, in window: UIWindow, onSeen: @escaping () -> Void = {}) -> Bool {
        WindowOrder.install()
        removeNow()
        guard appIsActive(), !keyboardIsInTheWay, !Self.hasSomethingUp(in: window) else { return false }

        let hint = ShakeHintView(config: config)
        // A window too small to hold it whole (a sliver of Split View, a window an app made for
        // something small): no hint there.
        let size = hint.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let inset = Self.bottomInset(in: window)
        let safe = window.bounds.inset(by: window.safeAreaInsets)
        guard safe.width >= size.width + 2 * Self.margin,
              window.bounds.maxY - inset - safe.minY >= size.height + 2 * Self.margin
        else { return false }

        hint.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(hint)
        let bottom = hint.bottomAnchor.constraint(equalTo: window.bottomAnchor, constant: -(inset + Self.margin))
        NSLayoutConstraint.activate([
            hint.trailingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -Self.margin),
            bottom,
            hint.leadingAnchor.constraint(
                greaterThanOrEqualTo: window.safeAreaLayoutGuide.leadingAnchor, constant: Self.margin
            ),
        ])
        window.layoutIfNeeded()
        guard !Self.isCovered(hint.frame, in: window) else {
            hint.removeFromSuperview()
            return false
        }

        // Right under the hint, so that the window's own views keep their places; seen by nobody,
        // and in no touch's way: it only tells of a layout. It leaves with the hint.
        let watcher = ShakeHintLayoutWatcher(frame: window.bounds)
        watcher.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        watcher.isUserInteractionEnabled = false
        watcher.isAccessibilityElement = false
        window.insertSubview(watcher, belowSubview: hint)
        hint.watcher = watcher
        watcher.onLayout = { [weak self] in
            // Once the window's own layout is through: the bars are where they will be.
            DispatchQueue.main.async { self?.windowChanged() }
        }

        view = hint
        self.watcher = watcher
        self.bottom = bottom
        root = window.rootViewController
        self.onSeen = onSeen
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

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.slide + seenAfter) { [weak self, weak hint] in
            guard let self, let hint, self.shows == show else { return }
            if self.isInSight(hint) {
                self.seen()
            } else if self.keyboardIsInTheWay {
                // Something came to the bottom of the screen that said nothing as it came.
                self.removeNow()
            }
        }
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
        return true
    }

    /// Take the hint off at once, with no animation: the next frame of the screen is without it.
    func removeNow() {
        onSeen = nil
        bottom = nil
        watcher?.removeFromSuperview()
        watcher = nil
        guard let view else { return }
        view.layer.removeAllAnimations()
        view.removeFromSuperview()
        self.view = nil
    }

    /// A screen of the app appeared, or the hint's window was laid out anew. With another root
    /// in the window the hint goes: it came for the screen that was there, and UIKit puts the
    /// new root's views over it. Otherwise it keeps clear of the bar that is at the bottom now.
    func windowChanged() {
        guard let view, let window = view.window else { return }
        guard window.rootViewController === root, !keyboardIsInTheWay else {
            removeNow()
            return
        }
        bottom?.constant = -(Self.bottomInset(in: window) + Self.margin)
    }

    /// Whether someone looking at the screen sees the hint: the app is in front, no keyboard or
    /// bar in a keyboard's place is up, and nothing of the app's lies over it, in its window or
    /// in a window above.
    private func isInSight(_ hint: ShakeHintView) -> Bool {
        guard let window = hint.window, hint.superview === window, !window.isHidden, window.alpha > 0.01,
              !keyboardIsInTheWay, appIsActive() else { return false }
        let above = window.subviews.drop { $0 !== hint }.dropFirst()
        return !above.contains { Self.isInTheWay($0, over: window.convert(hint.frame, to: $0)) }
            && !Self.isCovered(hint.frame, in: window)
    }

    private func seen() {
        let onSeen = self.onSeen
        self.onSeen = nil
        onSeen?()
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
    /// of the app's buttons. Measured as the hint appears, and again when the window is laid out
    /// anew or another screen appears (``windowChanged()``); never more than a third of the window.
    private static func bottomInset(in window: UIWindow) -> CGFloat {
        var inset = window.safeAreaInsets.bottom
        if let screen = UIApplication.cdv_showingScreen(), let view = screen.viewIfLoaded, view.window === window {
            let safe = view.convert(view.safeAreaLayoutGuide.layoutFrame, to: window)
            inset = max(inset, window.bounds.maxY - safe.maxY)
        }
        return min(inset, window.bounds.height / 3)
    }
}
extension ShakeHintView {
    /// Take every hint out of `window`, whichever presenter put it there. `true` if there was
    /// one. The screenshot of a window is never taken with a hint in it
    /// (`ScreenshotCapturer`).
    @discardableResult
    static func takeOut(of window: UIWindow) -> Bool {
        let hints = window.subviews.filter { $0 is ShakeHintView }
        for hint in hints {
            hint.layer.removeAllAnimations()
            hint.removeFromSuperview()
        }
        return !hints.isEmpty
    }
}

/// Where the first responder leaves itself when it is asked for (``ShakeHintPresenter``).
private enum FirstResponder {
    static weak var found: UIResponder?
}

private extension UIResponder {
    /// Sent to no target, an action goes to the first responder.
    @objc func catchdevNoteFirstResponder(_ sender: Any?) {
        FirstResponder.found = self
    }
}
/// Which of two windows at the same level is in front. The scene lists its windows in the order
/// they were made, and keeps that order whatever comes to the front. UIKit brings a window to the
/// front when it becomes visible, and when `makeKeyAndVisible()` is called on it, also when it is
/// already visible and key, which no notification says; `makeKey()` alone leaves it where it is.
/// So both are noted here, as they happen: the first by its notification, the second by giving
/// `UIWindow` a `makeKeyAndVisible` that notes the window and then runs what `UIWindow` had,
/// under its own name (as ``ShakeDetector`` does with `motionEnded`).
enum WindowOrder {
    /// When a window last came to the front, as a count. The window is held weakly and only
    /// compared by identity: nothing here sends it a message, so one that is going away is safe.
    private final class Front {
        weak var window: UIWindow?
        let count: Int
        init(_ window: UIWindow, _ count: Int) { self.window = window; self.count = count }
    }

    /// One for each window that came to the front, and is still there. Main thread only.
    private static var fronts: [Front] = []
    private static var count = 0

    private static let lock = NSLock()
    /// What `UIWindow` had for `makeKeyAndVisible` before ours, and ours. Behind ``lock``.
    private static var replaced: (original: IMP, ours: IMP)?
    private static var observer: NSObjectProtocol?

    /// Start noting, once: from the hint's first moment (``ShakeHintPresenter/show(_:in:onSeen:)``,
    /// and when the SDK schedules one). An app that turned the hint off with
    /// ``CatchDev/isShakeHintEnabled`` (or shake-to-report) before `start` never gets here. One
    /// whose hint the dashboard turned off does: that setting is downloaded after `start`. A
    /// window that came to the front before is behind every window noted since. Any thread.
    static func install() {
        lock.lock()
        defer { lock.unlock() }
        let selector = #selector(UIWindow.makeKeyAndVisible)
        guard replaced == nil, let method = class_getInstanceMethod(UIWindow.self, selector) else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: nil
        ) { note in
            if Thread.isMainThread, let window = note.object as? UIWindow { cameToTheFront(window) }
        }
        typealias MakeKeyAndVisible = @convention(c) (UIWindow, Selector) -> Void
        let imp = method_getImplementation(method)
        let original = unsafeBitCast(imp, to: MakeKeyAndVisible.self)
        let replacement: @convention(block) (UIWindow) -> Void = { window in
            original(window, selector)
            if Thread.isMainThread { cameToTheFront(window) }
        }
        let ours = imp_implementationWithBlock(replacement)
        class_replaceMethod(UIWindow.self, selector, ours, method_getTypeEncoding(method))
        replaced = (imp, ours)
    }

    /// For tests: stop noting, and forget what was noted. `UIWindow` gets back what it had, unless
    /// something replaced ours since. Main thread.
    static func uninstall() {
        lock.lock()
        defer { lock.unlock() }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let replaced, let method = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.makeKeyAndVisible)),
           method_getImplementation(method) == replaced.ours {
            method_setImplementation(method, replaced.original)
        }
        replaced = nil
        fronts = []
    }

    static func cameToTheFront(_ window: UIWindow) {
        count += 1
        fronts.removeAll { $0.window == nil || $0.window === window }
        fronts.append(Front(window, count))
    }

    private static func front(of window: UIWindow) -> Int? {
        fronts.first { $0.window === window }?.count
    }

    /// Whether `other` is in front of `window`, both at the same level. A window noted since
    /// ``install()`` is in front of one that wasn't, which last came to the front before. When
    /// neither was noted, the later in `windows` (the scene's) is in front.
    static func isInFront(_ other: UIWindow, of window: UIWindow, among windows: [UIWindow]) -> Bool {
        switch (front(of: other), front(of: window)) {
        case let (theirs?, mine?): return theirs > mine
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): break
        }
        guard let theirs = windows.firstIndex(of: other), let mine = windows.firstIndex(of: window) else { return false }
        return theirs > mine
    }
}
#endif
