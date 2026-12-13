import UIKit

/// Things an app does in its own window that the SDK's hint has to live with, turned on by a UI
/// test for its launch (``LaunchSwitch``). Each is off in the app as shipped.
enum HostStates {
    private static let taps = WindowTaps()

    static func apply(to window: UIWindow) {
        if LaunchSwitch.windowTap.isOn { taps.install(in: window) }
        if LaunchSwitch.keyboardUp.isOn { raiseKeyboard(in: window) }
        if LaunchSwitch.cornerButton.isOn { corner.install(in: window) }
    }

    private static let corner = CornerButton()

    /// A button of the app's in the bottom trailing corner, above the tab bar: where a send button
    /// or a floating action button is, and where the hint rests. Its title counts its taps.
    private final class CornerButton: NSObject {
        private var count = 0
        private let button = UIButton(type: .system)

        func install(in window: UIWindow) {
            guard let tabs = window.rootViewController as? UITabBarController else { return }
            tabs.loadViewIfNeeded()
            button.setTitle("Corner taps: 0", for: .normal)
            button.backgroundColor = .systemYellow
            button.accessibilityIdentifier = "example.cornerButton"
            button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            // In the app's own screen, not over it.
            tabs.view.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: tabs.view.safeAreaLayoutGuide.trailingAnchor),
                button.bottomAnchor.constraint(equalTo: tabs.tabBar.topAnchor),
                button.widthAnchor.constraint(equalToConstant: 260),
                button.heightAnchor.constraint(equalToConstant: 110),
            ])
        }

        @objc private func tapped() {
            count += 1
            button.setTitle("Corner taps: \(count)", for: .normal)
        }
    }

    /// "Tap anywhere to close the keyboard": a tap recognizer on the window, which sees every
    /// touch in the app. How often it fired is in a label the UI tests read.
    private final class WindowTaps: NSObject {
        private var count = 0
        private let label = UILabel()
        private weak var window: UIWindow?

        func install(in window: UIWindow) {
            self.window = window
            window.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            label.text = "0"
            label.font = .systemFont(ofSize: 8)
            label.accessibilityIdentifier = "example.windowTaps"
            label.translatesAutoresizingMaskIntoConstraints = false
            window.addSubview(label)
            NSLayoutConstraint.activate([
                label.trailingAnchor.constraint(equalTo: window.safeAreaLayoutGuide.trailingAnchor, constant: -4),
                label.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor),
            ])
        }

        @objc private func tapped() {
            count += 1
            label.text = String(count)
            window?.endEditing(true)
        }
    }

    /// The app opens on a text field that is being typed in, so the keyboard is up from the start.
    private static func raiseKeyboard(in window: UIWindow) {
        guard let screen = window.rootViewController?.view else { return }
        let field = UITextField()
        field.borderStyle = .roundedRect
        field.placeholder = "Search"
        field.accessibilityIdentifier = "example.searchField"
        field.translatesAutoresizingMaskIntoConstraints = false
        screen.addSubview(field)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: screen.safeAreaLayoutGuide.topAnchor, constant: 150),
            field.leadingAnchor.constraint(equalTo: screen.safeAreaLayoutGuide.leadingAnchor, constant: 40),
            field.widthAnchor.constraint(equalToConstant: 200),
        ])
        DispatchQueue.main.async { field.becomeFirstResponder() }
    }
}
