import SwiftUI
import XCTest
@_spi(CatchDevTesting) import CatchDev

/// UIKit-only logic that `swift test` (macOS, Foundation-only) can't reach.
final class ScreenNameResolutionTests: XCTestCase {
    func testUsesTitleWhenPresent() {
        let vc = UIViewController()
        vc.title = "Cart"
        XCTAssertEqual(ScreenName.resolve(vc), "Cart")
    }

    func testFallsBackToUnqualifiedClassName() {
        XCTAssertEqual(ScreenName.resolve(BareController()), "BareController")
    }

    func testEmptyTitleFallsBackToClassName() {
        let vc = BareController()
        vc.title = ""
        XCTAssertEqual(ScreenName.resolve(vc), "BareController")
    }

    func testOverrideWinsOverTitle() {
        let vc = NamedController()
        vc.title = "TitleShouldLose"
        XCTAssertEqual(ScreenName.resolve(vc), "Custom")
    }

    func testEmptyOverrideFallsThroughToTitle() {
        let vc = EmptyNamedController()
        vc.title = "FromTitle"
        XCTAssertEqual(ScreenName.resolve(vc), "FromTitle")
    }

    func testWhitespaceOnlyTitleFallsBackToClassName() {
        let vc = BareController()
        vc.title = "   \n\t "
        XCTAssertEqual(ScreenName.resolve(vc), "BareController")
    }

    func testWhitespaceOnlyOverrideFallsThroughToTitle() {
        let vc = WhitespaceNamedController()
        vc.title = "FromTitle"
        XCTAssertEqual(ScreenName.resolve(vc), "FromTitle")
    }

    // MARK: - The title in the navigation bar

    func testTheNavigationBarsTitleIsUsedWhereThereWasOnlyAClassName() {
        let vc = BareController()
        let navigation = UINavigationController(rootViewController: vc)
        XCTAssertEqual(ScreenName.resolve(vc), "BareController")
        vc.navigationItem.title = " "
        XCTAssertEqual(ScreenName.resolve(vc), "BareController")
        vc.navigationItem.title = "Cart"
        XCTAssertEqual(ScreenName.resolve(vc), "Cart")
        withExtendedLifetime(navigation) {}
    }

    func testTitleAndOverrideWinOverTheNavigationBarsTitle() {
        let titled = BareController()
        let named = NamedController()
        let navigation = UINavigationController()
        navigation.viewControllers = [titled, named]
        titled.navigationItem.title = "InTheBar"
        titled.title = "Title" // sets the one in the bar too
        titled.navigationItem.title = "InTheBar"
        named.navigationItem.title = "InTheBar"
        XCTAssertEqual(ScreenName.resolve(titled), "Title")
        XCTAssertEqual(ScreenName.resolve(named), "Custom")
    }

    /// UIKit makes a navigation item for any view controller that is asked for one.
    func testAControllerOutsideANavigationControllerIsNotAskedForItsItem() {
        let vc = AskedController()
        XCTAssertEqual(ScreenName.resolve(vc), "AskedController")
        XCTAssertFalse(vc.wasAsked)
    }

    // MARK: - Hosting controllers

    func testAHostingControllerIsCalledByTheAppsView() {
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: HomeView())), "HomeView")
        XCTAssertEqual(
            ScreenName.resolve(UIHostingController(rootView: HomeView().padding().modifier(Theme()).tint(.red))), "HomeView"
        )
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: ZStack { Color.red; HomeView() })), "HomeView")
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: Listing<Int>())), "Listing")
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: HomeView.Inner())), "HomeView.Inner")
        XCTAssertEqual(ScreenName.resolve(AppsGenericHost(rootView: HomeView())), "HomeView")
        // SwiftUI names something else before the view in these.
        let listening = HomeView().onReceive(NotificationCenter.default.publisher(for: .init("x"))) { _ in }
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: listening)), "HomeView")
        if #available(iOS 16, *) {
            let stack = NavigationStack(path: .constant([HomeView.Route.settings])) { HomeView() }
            XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: stack)), "HomeView")
        }
    }

    /// An `AnyView` says nothing by its type, but holds the app's view.
    func testAHostingControllerOfAnAnyViewIsCalledByTheViewInIt() {
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: AnyView(HomeView()))), "HomeView")
        XCTAssertEqual(
            ScreenName.resolve(UIHostingController(rootView: AnyView(HomeView().padding()).modifier(Theme()).tint(.red))), "HomeView"
        )
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: AnyView(Text("x")))), "Unnamed SwiftUI screen")
        XCTAssertEqual(
            ScreenName.resolve(UIHostingController(rootView: AnyView(Branching(signedIn: true).body))), "Unnamed SwiftUI screen"
        )
    }

    /// Nothing in it is the app's, or several views are, beside each other or one at a time.
    func testAHostingControllerSaysSoWhenNoViewOfTheAppsIsTheScreen() {
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: Text("x").padding())), "Unnamed SwiftUI screen")
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: VStack { HomeView.Inner(); HomeView() })), "Unnamed SwiftUI screen")
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: Branching(signedIn: false).body)), "Unnamed SwiftUI screen")
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: Branching(signedIn: true).body)), "Unnamed SwiftUI screen")
        if #available(iOS 16, *) {
            let split = NavigationSplitView { HomeView() } detail: { HomeView.Inner() }
            XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: split)), "Unnamed SwiftUI screen")
        }
        let routes = [HomeView.Route.settings]
        let tabs = TabView(selection: .constant(routes[0])) { HomeView() }
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: tabs)), "Unnamed SwiftUI screen")
        let list = List(selection: .constant(routes[0])) { HomeView() }
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: list)), "Unnamed SwiftUI screen")
        let rows = ScrollView { ForEach(routes, id: \.self) { _ in HomeView() } }
        XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: rows)), "Unnamed SwiftUI screen")
    }

    /// What a UIKit app with SwiftUI in it gets already: a title it set, and the name of its class.
    func testAHostingControllerOfTheAppsOwnKeepsItsNames() {
        let titled = UIHostingController(rootView: HomeView())
        titled.title = "Profile"
        XCTAssertEqual(ScreenName.resolve(titled), "Profile")
        XCTAssertEqual(ScreenName.resolve(AppsHost(rootView: HomeView())), "AppsHost")
    }
}

private final class AskedController: UIViewController {
    var wasAsked = false
    override var navigationItem: UINavigationItem {
        wasAsked = true
        return super.navigationItem
    }
}

private struct HomeView: View {
    enum Route { case settings }
    var body: some View { Text("Home") }
    struct Inner: View {
        var body: some View { Text("Inner") }
    }
}

private struct Listing<Item>: View {
    var body: some View { Text("Listing") }
}

private struct Theme: ViewModifier {
    func body(content: Content) -> some View { content.font(.body) }
}

/// An `if` as the app's whole window: its type names both screens.
private struct Branching {
    let signedIn: Bool
    @ViewBuilder var body: some View {
        if signedIn { HomeView() } else { HomeView.Inner() }
    }
}

private final class AppsHost: UIHostingController<HomeView> {}
private final class AppsGenericHost<Content: View>: UIHostingController<Content> {}

private final class BareController: UIViewController {}

private final class NamedController: UIViewController, CatchDevScreenNaming {
    var catchdevScreenName: String? { "Custom" }
}

private final class EmptyNamedController: UIViewController, CatchDevScreenNaming {
    var catchdevScreenName: String? { "" }
}

private final class WhitespaceNamedController: UIViewController, CatchDevScreenNaming {
    var catchdevScreenName: String? { "   " }
}
