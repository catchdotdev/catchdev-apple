import XCTest
@_spi(CatchDevTesting) import CatchDev

/// `CatchDev.setScreen`, in a UIKit app.
final class SetScreenTests: ScreenTestCase {
    private let home = HomeViewController()
    private lazy var navigation = UINavigationController(rootViewController: home)

    func testNamesTheScreenThatIsShowing() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])

        CatchDev.setScreen("Fights")

        XCTAssertEqual(screenOfAReport, "Fights")
        assertScreen("Fights", trail: ["HomeViewController", "Fights"])
    }

    func testANameSetInViewDidAppearIsTheOnlyOneInTheTrail() {
        show(UINavigationController(rootViewController: NamesItselfViewController()))
        assertScreen("Checkout", trail: ["Checkout"])
    }

    func testANameStaysWithItsScreenWhileTheUserIsElsewhere() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        CatchDev.setScreen("Fights")

        navigation.pushViewController(DetailViewController(), animated: true)
        assertScreen("DetailViewController", trail: ["HomeViewController", "Fights", "DetailViewController"])

        navigation.popViewController(animated: true)
        assertScreen("Fights", trail: ["HomeViewController", "Fights", "DetailViewController", "Fights"])
    }

    func testTheSameNameAgainIsNotAddedTwice() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        CatchDev.setScreen("Fights")
        CatchDev.setScreen("Fights")
        CatchDev.setScreen(" Fights\n")
        assertScreen("Fights", trail: ["HomeViewController", "Fights"])

        CatchDev.setScreen("Results")
        CatchDev.setScreen("Fights")
        assertScreen("Fights", trail: ["HomeViewController", "Fights", "Results", "Fights"])
    }

    func testNilAndBlankGoBackToTheAutomaticName() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        var trail = ["HomeViewController"]
        for none in [nil, "", " \n\t "] {
            CatchDev.setScreen("Fights")
            XCTAssertEqual(screenOfAReport, "Fights")
            CatchDev.setScreen(none)
            trail += ["Fights", "HomeViewController"]
            assertScreen("HomeViewController", trail: trail)
        }
    }

    func testANameIsTrimmedAndCutAt200Characters() {
        show(navigation)
        CatchDev.setScreen("  Fight card \n")
        XCTAssertEqual(screenOfAReport, "Fight card")
        CatchDev.setScreen("\n" + String(repeating: "é", count: 201))
        XCTAssertEqual(screenOfAReport, String(repeating: "é", count: 200))
        // Counted as the backend counts, in which an emoji is two, and never cut in half.
        CatchDev.setScreen("a" + String(repeating: "😀", count: 100))
        XCTAssertEqual(screenOfAReport, "a" + String(repeating: "😀", count: 99))
    }

    func testWithAutomaticBreadcrumbsOffTheTrailHoldsOnlyTheScreensTheAppNames() {
        CatchDev.isAutomaticBreadcrumbsEnabled = false
        show(navigation)
        assertScreen("HomeViewController", trail: [])
        CatchDev.setScreen("Fights")
        assertScreen("Fights", trail: ["Fights"])

        // A screen that isn't named, then one that names itself the other way: with automatic
        // breadcrumbs off, that name was never sent, and still isn't.
        navigation.pushViewController(DetailViewController(), animated: false)
        navigation.pushViewController(ConformingViewController(), animated: false)
        assertScreen("Conforming", trail: ["Fights"])

        navigation.popToRootViewController(animated: false)
        assertScreen("Fights", trail: ["Fights"])
        CatchDev.setScreen("Results")
        assertScreen("Results", trail: ["Fights", "Results"])
        CatchDev.setScreen(nil)
        assertScreen("HomeViewController", trail: ["Fights", "Results"])
    }

    /// A screen that appeared before is before it in the trail, even when it all happens at once.
    func testANameComesAfterTheScreensThatAppearedBeforeIt() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        ViewControllerTracker.shared.handleAppear(DetailViewController())
        CatchDev.setScreen("Fights")
        assertScreen("Fights", trail: ["HomeViewController", "DetailViewController", "Fights"])
    }

    /// An app may find out that its user is signed out when a screen appears. The trail it empties
    /// then was that user's, and so was the screen.
    func testAScreenThatAppearedJustBeforeAResetIsNotInTheNewTrail() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        navigation.pushViewController(SignsOutViewController(), animated: false)
        assertScreen("Anna's orders", trail: [])
    }

    /// `[CDVCatchDev setScreen:@"Fights"];`
    func testIsThereForObjectiveC() {
        show(navigation)
        _ = (CatchDev.self as AnyObject).perform(NSSelectorFromString("setScreen:"), with: "Fights")
        assertScreen("Fights", trail: ["Fights"])
    }

    func testCanBeCalledFromAnyThread() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        DispatchQueue.global().async { CatchDev.setScreen("From a queue") }
        assertScreen("From a queue", trail: ["HomeViewController", "From a queue"])

        // The app's view controllers are only ever asked on the main thread.
        let asked = ConformingViewController()
        navigation.pushViewController(asked, animated: false)
        assertScreen("Conforming", trail: ["HomeViewController", "From a queue", "Conforming"])
        asked.askedOffTheMainThread = false
        DispatchQueue.global().async { CatchDev.setScreen(nil) }
        assertScreen("Conforming", trail: ["HomeViewController", "From a queue", "Conforming"])
        XCTAssertFalse(asked.askedOffTheMainThread)
    }

    /// The name is for the app's screen, not for the alert that happens to be over it.
    func testNamesTheScreenUnderAnAlert() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        home.present(UIAlertController(title: "Delete this?", message: nil, preferredStyle: .alert), animated: false)
        // As before for an app that names nothing: the report is sent from the alert.
        assertScreen("Delete this?", trail: ["HomeViewController"])

        CatchDev.setScreen("Fights")
        assertScreen("Fights", trail: ["HomeViewController", "Fights"])

        home.dismiss(animated: false)
        assertScreen("Fights", trail: ["HomeViewController", "Fights"])
    }

    func testNamesTheScreenUnderTheReporter() {
        show(navigation)
        assertScreen("HomeViewController", trail: ["HomeViewController"])
        CatchDev.presentReporter()
        spin(until: { self.navigation.presentedViewController?.isBeingPresented == false })
        XCTAssertNotNil(navigation.presentedViewController, "precondition: the reporter is up")

        CatchDev.setScreen("Fights")
        navigation.dismiss(animated: false)

        assertScreen("Fights", trail: ["HomeViewController", "Fights"])
    }

    /// A presented screen of the app's, and a tab, are screens of their own.
    func testAPresentedScreenAndATabHaveTheirOwnNames() {
        let other = DetailViewController()
        let tabs = UITabBarController()
        tabs.viewControllers = [navigation, other]
        show(tabs)
        CatchDev.setScreen("Fights")
        assertScreen("Fights", trail: ["Fights"])

        tabs.selectedViewController = other
        assertScreen("DetailViewController", trail: ["Fights", "DetailViewController"])
        CatchDev.setScreen("Profile")
        assertScreen("Profile", trail: ["Fights", "DetailViewController", "Profile"])

        let sheet = UINavigationController(rootViewController: DetailViewController())
        tabs.present(sheet, animated: false)
        spin(until: { sheet.viewIfLoaded?.window != nil })
        CatchDev.setScreen("Edit profile")
        XCTAssertEqual(screenOfAReport, "Edit profile")

        tabs.dismiss(animated: false)
        spin(until: { tabs.presentedViewController == nil })
        XCTAssertEqual(screenOfAReport, "Profile")
        tabs.selectedViewController = navigation
        XCTAssertEqual(screenOfAReport, "Fights")
    }

    /// Many apps have view controllers of their own around everything, for a menu or a player.
    func testInsideViewControllersOfTheAppsItNamesThePageThatIsShowing() {
        show(ShellViewController(ShellViewController(navigation)))
        var trail = ["ShellViewController", "ShellViewController", "HomeViewController"]
        assertScreen("ShellViewController", trail: trail)
        CatchDev.setScreen("Fights")
        trail += ["Fights"]
        assertScreen("Fights", trail: trail)

        // The next page has no name, and not that of the page before it. As before for an app that
        // names nothing, the report is sent from the view controller around it.
        navigation.pushViewController(DetailViewController(), animated: false)
        trail += ["DetailViewController"]
        assertScreen("ShellViewController", trail: trail)
        navigation.popViewController(animated: false)
        trail += ["Fights"]
        assertScreen("Fights", trail: trail)
    }

    /// A menu of the app's own, with a navigation controller in it, waits left of the window, or is
    /// scaled to nothing.
    func testAMenuThatIsClosedIsNotTheScreen() {
        let shell = ShellViewController(navigation)
        let menu = UINavigationController(rootViewController: DetailViewController())
        show(shell)
        assertScreen("ShellViewController", trail: ["ShellViewController", "HomeViewController"])
        shell.addChild(menu)
        menu.view.frame = CGRect(x: -300, y: 0, width: 280, height: shell.view.bounds.height)
        shell.view.addSubview(menu.view)
        menu.didMove(toParent: shell)
        var trail = ["ShellViewController", "HomeViewController", "DetailViewController"]
        assertScreen("ShellViewController", trail: trail)

        navigation.pushViewController(NamesItselfViewController(), animated: false)
        trail += ["Checkout"]
        assertScreen("Checkout", trail: trail)
        navigation.pushViewController(DetailViewController(), animated: false)
        trail += ["DetailViewController"]
        assertScreen("ShellViewController", trail: trail)
        navigation.popViewController(animated: false)
        trail += ["Checkout"]
        assertScreen("Checkout", trail: trail)

        menu.view.frame.origin.x = 0
        CatchDev.setScreen("Menu")
        trail += ["Menu"]
        assertScreen("Menu", trail: trail)
        menu.view.transform = CGAffineTransform(scaleX: 0.01, y: 0.01)
        assertScreen("Checkout", trail: trail)
    }

    /// The pages of a carousel inside a screen are parts of it.
    func testACarouselLeavesTheScreenItIsInItsName() {
        let carousel = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        carousel.setViewControllers([HomeViewController()], direction: .forward, animated: false)
        show(ShellViewController(carousel))
        // Which of the two appears first depends on the iOS version.
        spin(until: { CatchDevReporterTesting.breadcrumbs.count == 2 })
        let trail = CatchDevReporterTesting.breadcrumbs
        XCTAssertEqual(trail.sorted(), ["HomeViewController", "ShellViewController"])
        XCTAssertEqual(screenOfAReport, "ShellViewController")
        CatchDev.setScreen("Product")
        assertScreen("Product", trail: trail + ["Product"])

        carousel.setViewControllers([DetailViewController()], direction: .forward, animated: false)
        assertScreen("Product", trail: trail + ["Product", "DetailViewController"])
    }

    /// Each page of a page view controller that is the whole screen is a screen of its own.
    func testAPageOfAPageViewControllerHasItsOwnName() {
        let first = HomeViewController()
        let second = DetailViewController()
        let pages = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        pages.setViewControllers([first], direction: .forward, animated: false)
        show(pages)
        CatchDev.setScreen("Round 1")
        assertScreen("Round 1", trail: ["Round 1"])

        pages.setViewControllers([second], direction: .forward, animated: false)
        assertScreen("DetailViewController", trail: ["Round 1", "DetailViewController"])
        CatchDev.setScreen("Round 2")
        assertScreen("Round 2", trail: ["Round 1", "DetailViewController", "Round 2"])
    }

    /// So is the page of a split view. A report is called by the page too, and not by the class of what
    /// it is in, unless the app has a name for that.
    func testAReportFromASplitViewIsCalledByThePageThatShows() {
        let split = UISplitViewController(style: .doubleColumn)
        for column in [UISplitViewController.Column.primary, .secondary] {
            split.setViewController(UINavigationController(rootViewController: DetailViewController()), for: column)
        }
        show(split)
        spin(until: { self.screenOfAReport == "DetailViewController" })
        XCTAssertEqual(screenOfAReport, "DetailViewController")
        split.title = "Inbox"
        XCTAssertEqual(screenOfAReport, "Inbox")
        CatchDev.setScreen("Message")
        XCTAssertEqual(screenOfAReport, "Message")
    }

    func testWithNoScreenThereIsNothingToName() {
        XCTAssertNil(UIApplication.cdv_showingScreen(in: nil))
        XCTAssertNil(UIApplication.cdv_showingScreen(in: UINavigationController()))
        XCTAssertNil(UIApplication.cdv_showingScreen(in: UITabBarController()))
    }
}

private final class HomeViewController: UIViewController {}
private final class DetailViewController: UIViewController {}

private final class NamesItselfViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        CatchDev.setScreen("Checkout")
    }
}

private final class SignsOutViewController: UIViewController {
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        CatchDev.setScreen("Anna's orders")
        CatchDev.reset()
    }
}

private final class ConformingViewController: UIViewController, CatchDevScreenNaming {
    var askedOffTheMainThread = false
    var catchdevScreenName: String? {
        if !Thread.isMainThread { askedOffTheMainThread = true }
        return "Conforming"
    }
}
