#if canImport(UIKit)
import UIKit

/// A floating "● Stop recording" pill shown in its own pass-through window while the
/// reporter is dismissed for a screen recording, so the host app stays fully interactive
/// underneath. Only the pill receives touches; everything else falls through to the host.
final class RecordingStopWindow {
    var onStop: (() -> Void)?
    private var window: UIWindow?

    func show() {
        let window: PassthroughWindow
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) {
            window = PassthroughWindow(windowScene: scene)
        } else {
            window = PassthroughWindow(frame: UIScreen.main.bounds)
        }
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear

        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root

        let pill = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Stop recording"
        config.image = UIImage(systemName: "stop.circle.fill")
        config.imagePadding = 7
        config.baseBackgroundColor = UIColor(white: 0.05, alpha: 0.92)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.titleTextAttributesTransformer = .init { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        pill.configuration = config
        pill.tintColor = .systemRed
        pill.accessibilityIdentifier = CatchDevReporterAccessibility.recordStop
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.addAction(UIAction { [weak self] _ in self?.onStop?() }, for: .touchUpInside)
        root.view.addSubview(pill)
        window.control = pill
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor, constant: 12),
            pill.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
            pill.heightAnchor.constraint(equalToConstant: 44),
        ])

        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

/// A window that takes only the touches landing on its control, so the app's own windows get
/// all the others.
///
/// It is the window that has to say so. UIKit gives a touch to the front-most window whose
/// `hitTest` answers, and a plain `UIWindow` answers with itself for any point inside its bounds
/// (here, the whole screen) that no subview claims. Until 0.1.6 only the root view passed touches
/// on, so this window kept every tap and the app could not be used while it was recorded.
private final class PassthroughWindow: UIWindow {
    weak var control: UIView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let control, let hit = super.hitTest(point, with: event), hit.isDescendant(of: control) else {
            return nil
        }
        return hit
    }
}
#endif
