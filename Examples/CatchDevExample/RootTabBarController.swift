import UIKit

/// CafeFinder's three tabs, each a navigation stack, so the UI tests can take a path that isn't
/// flat (push within a tab, switch tabs) and check the trail of screens it leaves.
///
/// ```
/// Nearby  → Nearby → Kiln Coffee → Directions
/// Areas   → Areas → Old Town
/// Account → Account → Favourites
/// ```
final class RootTabBarController: UITabBarController {
    override func viewDidLoad() {
        super.viewDidLoad()

        let nearby = UINavigationController(rootViewController: NearbyViewController())
        nearby.tabBarItem = UITabBarItem(title: "Nearby", image: UIImage(systemName: "cup.and.saucer"), tag: 0)

        let areas = UINavigationController(rootViewController: AreasViewController())
        areas.tabBarItem = UITabBarItem(title: "Areas", image: UIImage(systemName: "map"), tag: 1)

        let account = UINavigationController(rootViewController: AccountViewController())
        account.tabBarItem = UITabBarItem(
            title: "Account", image: UIImage(systemName: "person.crop.circle"), tag: 2
        )

        viewControllers = [nearby, areas, account]
    }
}
