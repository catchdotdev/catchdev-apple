import SwiftUI
import XCTest
@_spi(CatchDevTesting) import CatchDev

/// The SwiftUI modifier `catchdevScreen(_:)`: which screen it names, and for how long.
final class CatchdevScreenTests: ScreenTestCase {
    private let model = Model()

    // MARK: - Screens that view controllers come and go with

    func testNamesAPushedScreenAndLeavesTheOthersAlone() {
        show(Stack(model: model))
        assertScreen("Fights", trail: ["Fights"])

        // The new screen is named while the push is still running and the old one is on screen.
        model.path = ["order"]
        assertScreen("Order", trail: ["Fights", "Order"])
        model.path = ["order", "untouched"]
        assertScreen("Untouched title", trail: ["Fights", "Order", "Untouched title"])
        model.path = ["order"]
        assertScreen("Order", trail: ["Fights", "Order", "Untouched title", "Order"])
        model.path = []
        assertScreen("Fights", trail: ["Fights", "Order", "Untouched title", "Order", "Fights"])
    }

    func testNamesTheContentOfATab() {
        show(Tabs(model: model))
        assertScreen("Fights", trail: ["Fights"])
        model.tab = 1
        assertScreen("My profile", trail: ["Fights", "My profile"])
        // Outside the tab's `tabItem` it names the tab just the same, and the tab keeps its label.
        model.tab = 2
        assertScreen("My settings", trail: ["Fights", "My profile", "My settings"])
        XCTAssertEqual(tabLabels, ["Fights", "Profile", "Settings"])
        model.tab = 0
        assertScreen("Fights", trail: ["Fights", "My profile", "My settings", "Fights"])
    }

    /// A user who taps through the tabs: one that is gone again before it is looked at is in the
    /// trail under its name, or not at all.
    func testATabThatIsLeftAtOnceIsNeverCalledByItsLabel() {
        show(Tabs(model: model))
        assertScreen("Fights", trail: ["Fights"])
        for tab in [1, 2, 1, 0, 2, 1, 0] {
            model.tab = tab
            spin(until: { false }, timeout: 0.03)
        }
        spin(until: { self.screenOfAReport == "Fights" })
        spin(until: { false }, timeout: 0.5)
        XCTAssertEqual(Set(CatchDevReporterTesting.breadcrumbs).subtracting(["Fights", "My profile", "My settings"]), [])
        XCTAssertEqual(CatchDevReporterTesting.breadcrumbs.last, "Fights")
    }

    func testNamesWhatASheetAndACoverShow() {
        show(Stack(model: model))
        assertScreen("Fights", trail: ["Fights"])
        model.sheet = true
        assertScreen("Edit profile", trail: ["Fights", "Edit profile"])
        model.sheet = false
        assertScreen("Fights", trail: ["Fights", "Edit profile", "Fights"])
        model.cover = true
        assertScreen("Onboarding", trail: ["Fights", "Edit profile", "Fights", "Onboarding"])
        model.cover = false
        assertScreen("Fights", trail: ["Fights", "Edit profile", "Fights", "Onboarding", "Fights"])
    }

    // MARK: - One view controller for several screens

    func testNamesEachScreenOfASwitcherInsideOneHostingController() {
        for animated in [false, true] {
            model.tab = 0
            show(Switcher(model: model))
            assertScreen("Fights", trail: ["Fights"])
            withAnimation(animated ? .default : nil) { model.tab = 1 }
            assertScreen("My profile", trail: ["Fights", "My profile"])
            withAnimation(animated ? .default : nil) { model.tab = 0 }
            assertScreen("Fights", trail: ["Fights", "My profile", "Fights"])
        }
    }

    /// What fades in is transparent until its animation is over. The trail waits for it, also when
    /// the screen before it had no name, and a whole stack is never there under its title.
    func testAScreenThatFadesInIsInTheTrailByItsName() {
        for stack in [false, true] {
            model.inner = false
            show(Gate(model: model, stack: stack))
            assertScreen("Gate", trail: ["Gate"])
            withAnimation { model.inner = true }
            assertScreen("Fights", trail: ["Gate", "Fights"])
        }
    }

    func testTheInnerOfTwoCountsAndTheOuterIsBackWhenItGoes() {
        show(Nested(model: model))
        assertScreen("Outer", trail: ["Outer"])
        model.inner = true
        assertScreen("Inner", trail: ["Outer", "Inner"])
        model.inner = false
        assertScreen("Outer", trail: ["Outer", "Inner", "Outer"])

        // Also when the outer one is the one that was set last.
        model.inner = true
        assertScreen("Inner", trail: ["Outer", "Inner", "Outer", "Inner"])
        model.outer = "Outside"
        assertScreen("Inner", trail: ["Outer", "Inner", "Outer", "Inner"])
        model.inner = false
        assertScreen("Outside", trail: ["Outer", "Inner", "Outer", "Inner", "Outside"])
    }

    /// Both come in one update: the trail has the one that counts.
    func testTwoThatComeTogetherAreOneScreen() {
        model.inner = true
        show(Nested(model: model))
        assertScreen("Inner", trail: ["Inner"])
    }

    func testTheNameCanChangeWhileTheScreenIsUp() {
        show(Renamed(model: model))
        assertScreen("Round 1", trail: ["Round 1"])
        model.name = "Round 2"
        assertScreen("Round 2", trail: ["Round 1", "Round 2"])
        model.other += 1 // an update that leaves the name as it is
        assertScreen("Round 2", trail: ["Round 1", "Round 2"])
    }

    /// A sheet to sign in with closes, and the screen under it is another by then. The sheet has no
    /// name of its own, so nothing but the new name tells.
    func testANameThatComesWhileASheetCloses() {
        show(SignIn(model: model))
        assertScreen("Welcome", trail: ["Welcome"])
        model.sheet = true
        assertScreen("SignInForm", trail: ["Welcome", "SignInForm"])
        model.inner = true
        model.sheet = false
        assertScreen("Fights", trail: ["Welcome", "SignInForm", "Fights"])
    }

    func testNoNameLeavesTheScreenItsAutomaticOne() {
        show(Renamed(model: model))
        assertScreen("Round 1", trail: ["Round 1"])
        for none in [nil, "", " \n"] {
            model.name = none
            spin(until: { self.screenOfAReport == "Renamed" })
            XCTAssertEqual(screenOfAReport, "Renamed")
        }
        // Going back to the automatic name is no new screen.
        assertScreen("Renamed", trail: ["Round 1"])
        model.name = "  Round 3  "
        assertScreen("Round 3", trail: ["Round 1", "Round 3"])
        model.name = String(repeating: "x", count: 201)
        assertScreen(
            String(repeating: "x", count: 200), trail: ["Round 1", "Round 3", String(repeating: "x", count: 200)]
        )
    }

    // MARK: - Around a container

    func testAroundAStackItNamesTheFirstScreenAndNotTheOnesPushed() {
        show(Around(model: model))
        assertScreen("Shop", trail: ["Shop"])
        model.path = ["untouched"]
        assertScreen("Untouched title", trail: ["Shop", "Untouched title"])
        model.path = []
        assertScreen("Shop", trail: ["Shop", "Untouched title", "Shop"])
    }

    func testAroundATabViewItNamesTheSelectedTab() {
        show(AroundTabs(model: model))
        assertScreen("Tab 0", trail: ["Tab 0"])
        model.tab = 1
        assertScreen("Tab 1", trail: ["Tab 0", "Tab 1"])
    }

    // MARK: - Screens that are there but hidden

    func testAHiddenScreenDoesNotGiveItsNameToTheOneThatShows() {
        show(KeptAlive(model: model))
        spin(until: { self.screenOfAReport == "Fights" })
        XCTAssertEqual(screenOfAReport, "Fights")
        model.tab = 1
        spin(until: { self.screenOfAReport == "My profile" })
        XCTAssertEqual(screenOfAReport, "My profile")
        model.tab = 0
        spin(until: { self.screenOfAReport == "Fights" })
        XCTAssertEqual(screenOfAReport, "Fights")
    }

    /// ... nor is it in the trail: the user hasn't been there.
    func testAStackThatIsKeptHiddenIsNotInTheTrail() {
        show(KeptAliveStacks(model: model))
        assertScreen("Fights", trail: ["Fights"])
        model.tab = 1
        spin(until: { self.screenOfAReport == "My profile" })
        XCTAssertEqual(screenOfAReport, "My profile")
    }

    func testAPagedTabViewIsCalledByThePageThatShows() {
        show(Paged(model: model))
        spin(until: { self.screenOfAReport == "Page 0" })
        for page in [1, 2, 1, 0] {
            model.tab = page
            spin(until: { self.screenOfAReport == "Page \(page)" })
            spin(until: { false }, timeout: 0.5)
            XCTAssertEqual(screenOfAReport, "Page \(page)")
        }
    }

    /// The same with UIKit's pages inside a SwiftUI screen, as many apps still have them. (UIKit asks
    /// for the pages next to the one that shows, and has them ready.)
    func testInACarouselItNamesTheScreenAroundItByThePageThatShows() {
        let steps = Steps()
        steps.turn(to: 1)
        show(Carousel(pages: steps.carousel))
        assertScreen("Step 1", trail: ["Step 1"])
        steps.turn(to: 2)
        assertScreen("Step 2", trail: ["Step 1", "Step 2"])
        steps.turn(to: 1)
        assertScreen("Step 1", trail: ["Step 1", "Step 2", "Step 1"])
    }

    // MARK: - In a UIKit app

    func testInsideAViewControllerOfTheAppsItNamesThatScreen() {
        let root = ShellViewController(UIHostingController(rootView: Renamed(model: model)))
        show(UINavigationController(rootViewController: root))
        assertScreen("Round 1", trail: ["Round 1"])
        model.name = "Round 2"
        assertScreen("Round 2", trail: ["Round 1", "Round 2"])
        model.name = nil
        assertScreen("ShellViewController", trail: ["Round 1", "Round 2"])
    }

    /// Halfway through a swipe back the screen below is there already, and the user can change
    /// their mind.
    func testASwipeBackThatIsGivenUpAddsNothing() {
        let navigation = UINavigationController()
        navigation.viewControllers = [
            UIHostingController(rootView: Bout(text: "The fights").catchdevScreen("Fights")),
            UIHostingController(rootView: Bout(text: "An order").catchdevScreen("Order")),
        ]
        show(navigation)
        assertScreen("Order", trail: ["Order"])

        for givenUp in [true, false] {
            let swipe = SwipeBack()
            navigation.delegate = swipe
            navigation.popViewController(animated: true)
            spin(until: { false }, timeout: 0.2)
            swipe.interaction.update(0.3)
            assertScreen("Fights", trail: ["Order"])
            givenUp ? swipe.interaction.cancel() : swipe.interaction.finish()
            spin(until: { navigation.transitionCoordinator == nil })
            navigation.delegate = nil
            if givenUp {
                assertScreen("Order", trail: ["Order"])
            } else {
                assertScreen("Fights", trail: ["Order", "Fights"])
            }
        }
    }

    /// Together with `setScreen` on one screen, the last one set counts.
    func testWithSetScreenTheLastNameSetCounts() {
        show(Renamed(model: model))
        assertScreen("Round 1", trail: ["Round 1"])
        CatchDev.setScreen("Called")
        assertScreen("Called", trail: ["Round 1", "Called"])
        model.other += 1
        assertScreen("Called", trail: ["Round 1", "Called"])
        model.name = "Round 2"
        assertScreen("Round 2", trail: ["Round 1", "Called", "Round 2"])
        CatchDev.setScreen("Called again")
        CatchDev.setScreen(nil)
        assertScreen("Round 2", trail: ["Round 1", "Called", "Round 2", "Called again", "Round 2"])
    }

    func testWithAutomaticBreadcrumbsOffTheTrailHoldsOnlyTheNamedScreens() {
        CatchDev.isAutomaticBreadcrumbsEnabled = false
        show(Stack(model: model))
        assertScreen("Fights", trail: ["Fights"])
        model.path = ["untouched"]
        assertScreen("Untouched title", trail: ["Fights"])
        model.path = ["order"]
        assertScreen("Order", trail: ["Fights", "Order"])
    }

    // MARK: - Nothing to see, tap or read

    func testChangesNoLayoutAndTakesNoTaps() throws {
        let sizes = [false, true].map { named in
            UIHostingController(rootView: Row(named: named)).sizeThatFits(in: CGSize(width: 320, height: 1000))
        }
        XCTAssertEqual(sizes[0], sizes[1])
        XCTAssertGreaterThan(sizes[0].height, 0)

        show(Row(named: true))
        let root = try XCTUnwrap(window)
        spin(until: { !self.markers(in: root).isEmpty })
        let markers = markers(in: root)
        XCTAssertEqual(markers.count, 2)
        for marker in markers {
            XCTAssertEqual(marker.bounds.size, .zero)
            let point = marker.convert(CGPoint.zero, to: root)
            XCTAssertFalse(root.hitTest(point, with: nil)?.isDescendant(of: marker) ?? false)
        }
    }

    private func markers(in view: UIView) -> [UIView] {
        (String(describing: type(of: view)) == "ScreenMarker" ? [view] : []) + view.subviews.flatMap(markers)
    }

    private var tabLabels: [String?] {
        func find(_ controller: UIViewController?) -> UITabBarController? {
            (controller as? UITabBarController) ?? controller?.children.lazy.compactMap(find).first
        }
        return find(window?.rootViewController)?.tabBar.items?.map(\.title) ?? []
    }
}

/// A pop that follows a finger, as the system's swipe from the edge does.
private final class SwipeBack: NSObject, UINavigationControllerDelegate, UIViewControllerAnimatedTransitioning {
    let interaction = UIPercentDrivenInteractiveTransition()

    func navigationController(
        _ navigationController: UINavigationController, animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController, to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? { self }

    func navigationController(
        _ navigationController: UINavigationController, interactionControllerFor animationController: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? { interaction }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.3 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let leaving = context.view(forKey: .from), let coming = context.view(forKey: .to) else { return }
        context.containerView.insertSubview(coming, belowSubview: leaving)
        UIView.animate(withDuration: 0.3) {
            leaving.transform = CGAffineTransform(translationX: leaving.bounds.width, y: 0)
        } completion: { _ in
            leaving.transform = .identity
            context.completeTransition(!context.transitionWasCancelled)
        }
    }
}

/// Three pages, each with its own name.
private final class Steps: NSObject, UIPageViewControllerDataSource {
    let carousel = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
    private let pages: [UIViewController] = (1...3).map { step in
        UIHostingController(rootView: Text("Step \(step)").catchdevScreen("Step \(step)"))
    }

    override init() {
        super.init()
        carousel.dataSource = self
    }

    func turn(to step: Int) {
        let isShowing = carousel.viewIfLoaded?.window != nil
        let isBack = carousel.viewControllers?.first.map { $0 !== pages[0] } ?? false
        carousel.setViewControllers([pages[step - 1]], direction: isBack ? .reverse : .forward, animated: isShowing)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        pages.prefix { $0 !== viewController }.last
    }

    func pageViewController(
        _ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        pages.drop { $0 !== viewController }.dropFirst().first
    }
}

private final class Model: ObservableObject {
    @Published var path: [String] = []
    @Published var tab = 0
    @Published var sheet = false
    @Published var cover = false
    @Published var inner = false
    @Published var outer = "Outer"
    @Published var name: String? = "Round 1"
    @Published var other = 0
}

private struct Pages: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: String.self) { page in
            if page == "order" {
                Text("An order").navigationTitle("Anna's order").catchdevScreen("Order")
            } else {
                Text("Not named").navigationTitle("Untouched title")
            }
        }
    }
}

private struct Stack: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationStack(path: $model.path) {
            Text("The fights").navigationTitle("Home").catchdevScreen("Fights").modifier(Pages())
        }
        .sheet(isPresented: $model.sheet) { Text("A form").catchdevScreen("Edit profile") }
        .fullScreenCover(isPresented: $model.cover) { Text("Welcome").catchdevScreen("Onboarding") }
    }
}

private struct Tabs: View {
    @ObservedObject var model: Model

    var body: some View {
        TabView(selection: $model.tab) {
            Stack(model: model)
                .tabItem { Label("Fights", systemImage: "list.bullet") }
                .tag(0)
            Text("The profile")
                .catchdevScreen("My profile")
                .tabItem { Label("Profile", systemImage: "person") }
                .tag(1)
            Text("The settings")
                .tabItem { Label("Settings", systemImage: "gear") }
                .tag(2)
                .catchdevScreen("My settings")
        }
    }
}

private struct Switcher: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack {
            if model.tab == 0 {
                Text("The fights").catchdevScreen("Fights")
            } else {
                Text("The profile").catchdevScreen("My profile")
            }
            Divider()
        }
    }
}

private struct Gate: View {
    @ObservedObject var model: Model
    let stack: Bool

    var body: some View {
        VStack {
            if !model.inner {
                Text("Sign in")
            } else if stack {
                NavigationStack { Text("The fights").navigationTitle("Anna's fights").catchdevScreen("Fights") }
            } else {
                Text("The fights").catchdevScreen("Fights")
            }
        }
    }
}

private struct SignIn: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack {
            if model.inner {
                Text("The fights").catchdevScreen("Fights")
            } else {
                Text("Welcome").catchdevScreen("Welcome")
            }
        }
        .sheet(isPresented: $model.sheet) { SignInForm() }
    }
}

private struct SignInForm: View {
    var body: some View { Text("Sign in") }
}

private struct Nested: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack {
            Text("Outside")
            if model.inner { Text("Inside").catchdevScreen("Inner") }
        }
        .catchdevScreen(model.outer)
    }
}

private struct Renamed: View {
    @ObservedObject var model: Model

    var body: some View {
        Bout(text: "\(model.other)").catchdevScreen(model.name)
    }
}

private struct Around: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationStack(path: $model.path) {
            Text("The shop").navigationTitle("Anna's shop").modifier(Pages())
        }
        .catchdevScreen("Shop")
    }
}

private struct AroundTabs: View {
    @ObservedObject var model: Model

    var body: some View {
        TabView(selection: $model.tab) {
            Text("One").tabItem { Text("One") }.tag(0)
            NavigationStack { Text("Two").navigationTitle("Two") }.tabItem { Text("Two") }.tag(1)
        }
        .catchdevScreen("Tab \(model.tab)")
    }
}

/// Tabs of the app's own that stay alive behind the one that shows.
private struct KeptAlive: View {
    @ObservedObject var model: Model

    var body: some View {
        ZStack {
            Text("The fights").catchdevScreen("Fights").opacity(model.tab == 0 ? 1 : 0)
            Text("The profile").catchdevScreen("My profile").opacity(model.tab == 1 ? 1 : 0)
        }
    }
}

private struct KeptAliveStacks: View {
    @ObservedObject var model: Model

    var body: some View {
        ZStack {
            NavigationStack { Text("The fights").navigationTitle("Home").catchdevScreen("Fights") }
                .opacity(model.tab == 0 ? 1 : 0)
            NavigationStack { Text("The profile").navigationTitle("Anna").catchdevScreen("My profile") }
                .opacity(model.tab == 1 ? 1 : 0)
        }
    }
}

private struct Paged: View {
    @ObservedObject var model: Model

    var body: some View {
        TabView(selection: $model.tab) {
            ForEach(0..<3) { Text("Page \($0)").catchdevScreen("Page \($0)").tag($0) }
        }
        .tabViewStyle(.page)
    }
}

private struct Bout: View {
    let text: String
    var body: some View { Text(text) }
}

private struct Row: View {
    let named: Bool

    var body: some View {
        HStack(spacing: 10) {
            if named {
                Button("One") {}.catchdevScreen("One")
                Text("Two, which is long enough to take a second line on a phone").catchdevScreen("Two")
            } else {
                Button("One") {}
                Text("Two, which is long enough to take a second line on a phone")
            }
        }
        .padding()
    }
}
