import UIKit

/// The first tab: the cafés near you. Every screen here goes by its title, as a UIKit screen does
/// in a report, so the app names none of them.
final class NearbyViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Nearby"
        setContent([
            makeLabel("Cafés near you"),
            makeButton(title: "Kiln Coffee", identifier: "example.nearby.cafe") { [weak self] in
                self?.push(CafeViewController())
            },
        ])
    }
}

/// One café, under its own name.
final class CafeViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Kiln Coffee"
        setContent([
            makeLabel("Old Town. On the menu: flat white, cardamom bun."),
            makeButton(title: "Directions", identifier: "example.cafe.directions") { [weak self] in
                self?.push(DirectionsViewController())
            },
        ])
    }
}

final class DirectionsViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Directions"
        setContent([makeLabel("Head for Old Town. It is 6 minutes on foot.")])
    }
}
