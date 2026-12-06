import UIKit

/// The third tab: the member's account, and the cafés they keep.
final class AccountViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Account"
        setContent([
            makeLabel("Ana"),
            makeButton(title: "Favourites", identifier: "example.account.favourites") { [weak self] in
                self?.push(FavouritesViewController())
            },
        ])
    }
}

final class FavouritesViewController: DemoViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Favourites"
        setContent([makeLabel("Kiln Coffee and Moss & Bean.")])
    }
}
