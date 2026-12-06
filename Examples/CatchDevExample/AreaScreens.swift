import UIKit

/// The second tab: the parts of town the cafés are in.
final class AreasViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Areas"
        setContent([
            makeLabel("Where the cafés are"),
            makeButton(title: "Old Town", identifier: "example.areas.area") { [weak self] in
                self?.push(AreaViewController())
            },
        ])
    }
}

final class AreaViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Old Town"
        setContent([makeLabel("One café here: Kiln Coffee.")])
    }
}
