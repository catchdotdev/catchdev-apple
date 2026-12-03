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

    /// What fades in is transparent until its animation is over, and what slides in is beside the
    /// window. The trail waits for it, also when the screen before it had no name, and a whole stack
    /// is never there under its title.
    func testAScreenThatFadesOrSlidesInIsInTheTrailByItsName() {
        for transition in [AnyTransition.opacity, .move(edge: .trailing)] {
            for stack in [false, true] {
                model.inner = false
                show(Gate(model: model, stack: stack, transition: transition))
                assertScreen("Gate", trail: ["Gate"])
                withAnimation { model.inner = true }
                assertScreen("Fights", trail: ["Gate", "Fights"])
            }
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

    /// An app with a tab bar of its own: a stack for each tab, and one name around them that changes
    /// along. It changes a moment before the new stack is there, and the two are one screen.
    func testAroundStacksThatTheAppSwitchesBetweenItNamesTheOneThatShows() {
        for transition in [AnyTransition.identity, .opacity] {
            model.tab = 0
            show(AroundStacks(model: model, transition: transition))
            assertScreen("Tab 0", trail: ["Tab 0"])
            withAnimation { model.tab = 1 }
            assertScreen("Tab 1", trail: ["Tab 0", "Tab 1"])
            withAnimation { model.tab = 0 }
            assertScreen("Tab 0", trail: ["Tab 0", "Tab 1", "Tab 0"])
        }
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
    /// for the pages next to the one that shows, and has them ready.) Each can also be a stack, whose
    /// pages are screens.
    func testInACarouselItNamesTheScreenByThePageThatShows() {
        let pages: [(Int) -> AnyView] = [
            { AnyView(Text("Step \($0)").catchdevScreen("Step \($0)")) },
            { step in AnyView(NavigationStack { Text("Step \(step)").navigationTitle("Title").catchdevScreen("Step \(step)") }) },
        ]
        for page in pages {
            let steps = Steps(page)
            steps.turn(to: 1)
            show(Carousel(pages: steps.carousel))
            assertScreen("Step 1", trail: ["Step 1"])
            steps.turn(to: 2)
            assertScreen("Step 2", trail: ["Step 1", "Step 2"])
            steps.turn(to: 1)
            assertScreen("Step 1", trail: ["Step 1", "Step 2", "Step 1"])
        }
    }

    /// A menu that is a part of the screen waits beside it, and a player below.
    func testOnAMenuThatIsClosedItDoesNotCount() {
        for closed in [CGSize(width: -300, height: 0), CGSize(width: 0, height: 1500)] {
            model.inner = false
            show(Menu(model: model, closed: closed))
            assertScreen("Outer", trail: ["Outer"])
            for isOpen in [true, false] {
                model.inner = isOpen
                spin(until: { self.screenOfAReport == (isOpen ? "Menu" : "Outer") })
                XCTAssertEqual(screenOfAReport, isOpen ? "Menu" : "Outer")
            }
        }
    }

    /// Pages that the user scrolls to, all of them in one hosting controller. Some are made ahead of
    /// time, some stay. The next one may look in from the side. In an app in Arabic they go from right
    /// to left. A screen that is narrower than the window (a sheet on an iPad) has the next page
    /// beside it, inside the window.
    func testOfPagesSideBySideItNamesTheOneThatShows() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for (isLazy, isNarrow, part) in [(false, false, 1), (true, false, 1), (false, true, 1), (false, false, 0.8)] {
                let pages = Pager(isLazy: isLazy, part: part).environment(\.layoutDirection, direction)
                let navigation = UINavigationController(rootViewController: UIHostingController(rootView: pages))
                show(ShellViewController(navigation))
                if isNarrow { navigation.view.frame.size.width /= 2 }
                spin(until: { (self.find(UIScrollView.self, in: navigation.view)?.contentSize.width ?? 0) > 0 })
                let scrollView = try XCTUnwrap(find(UIScrollView.self, in: navigation.view))
                let width = { part * scrollView.bounds.width }
                let shows = {
                    let place = Int(scrollView.bounds.midX / width())
                    return "Page \(direction == .leftToRight ? place : 2 - place)"
                }

                spin(until: { self.screenOfAReport == shows() })
                spin(until: { false }, timeout: 0.3)
                var seen = ["ShellViewController"]
                // From right to left, iOS 16 begins with the last page.
                for page in shows() == "Page 2" ? [2, 1, 0, 1, 2] : [0, 1, 2, 1, 0] {
                    seen.append("Page \(page)")
                    let middle = ((direction == .leftToRight ? CGFloat(page) : 2 - CGFloat(page)) + 0.5) * width()
                    let end = scrollView.contentSize.width - scrollView.bounds.width
                    let x = min(max(0, middle - scrollView.bounds.width / 2), end)
                    scrollView.setContentOffset(CGPoint(x: x, y: scrollView.contentOffset.y), animated: true)
                    spin(until: { self.screenOfAReport == "Page \(page)" })
                    spin(until: { false }, timeout: 0.3)
                    let variant = "\(direction), lazy: \(isLazy), narrow: \(isNarrow), \(part) wide"
                    XCTAssertEqual(screenOfAReport, "Page \(page)", variant)
                    // The trail can miss a page, but has none that the user hasn't been on.
                    XCTAssertEqual(Set(CatchDevReporterTesting.breadcrumbs).subtracting(seen), [], variant)
                }
            }
        }
    }

    /// The name on a text that is longer than the screen counts wherever the user has scrolled to,
    /// also inside another one, and in a sheet that covers little of the window.
    func testOnALongTextItCountsWhereverThatIsScrolledTo() throws {
        show(LongText(model: model))
        for isSheet in [false, true] {
            model.sheet = isSheet
            spin(until: { self.screenOfAReport == "Terms" })
            let screen = try XCTUnwrap(UIApplication.cdv_showingScreen())
            let scrollView = try XCTUnwrap(find(UIScrollView.self, in: screen.view))
            let end = scrollView.contentSize.height - scrollView.bounds.height
            XCTAssertGreaterThan(end, scrollView.bounds.height, "precondition: a long text")
            for offset in [0, end / 2, end] {
                scrollView.contentOffset.y = offset
                spin(until: { false }, timeout: 0.2)
                XCTAssertEqual(screenOfAReport, "Terms", "at \(offset) of \(end)")
            }
        }
    }

    /// It may also be on a small part of the screen that is scrolled away, or on nothing to see.
    func testOnAHeaderThatIsScrolledAwayOrOnSomethingEmptyItStillCounts() throws {
        show(ScrollView {
            Text("The venue").catchdevScreen("Venue")
            ForEach(0..<100) { Text("Bout \($0)") }
        })
        assertScreen("Venue", trail: ["Venue"])
        let scrollView = try XCTUnwrap(find(UIScrollView.self, in: window))
        scrollView.contentOffset.y = scrollView.contentSize.height - scrollView.bounds.height
        assertScreen("Venue", trail: ["Venue"])

        show(VStack { Color.clear.frame(height: 0).catchdevScreen("Venue") }.catchdevScreen("Outer"))
        assertScreen("Venue", trail: ["Venue"])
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

        // What takes a touch, all over the window: what is named, and what can be seen between it.
        let touched = try [false, true].map { named in
            show(ZStack { Behind(); Row(named: named) })
            let root = try XCTUnwrap(window)
            let besideTheRow = CGPoint(x: root.bounds.midX, y: root.bounds.maxY - 100)
            spin(until: {
                root.hitTest(besideTheRow, with: nil) is UIControl && self.markers(in: root).count == (named ? 2 : 0)
            })
            XCTAssertEqual(markers(in: root).map(\.bounds.size), named ? [.zero, .zero] : [])
            return stride(from: 2, to: root.bounds.height, by: 4).flatMap { y in
                stride(from: 2, to: root.bounds.width, by: 4).map { x in
                    root.hitTest(CGPoint(x: x, y: y), with: nil).map { String(describing: type(of: $0)) }
                }
            }
        }
        XCTAssertEqual(touched[0], touched[1])
        XCTAssertGreaterThan(Set(touched[0]).count, 1, "precondition: a touch reaches both")
    }

    /// Where SwiftUI draws by itself, it puts a yellow placeholder in the place of a UIKit view: in a
    /// picture that an app makes of a view to share it, and in a `drawingGroup`.
    @MainActor
    func testAPictureOfANamedViewIsTheSameAsWithoutTheName() throws {
        func picture(named: Bool, drawingGroup: Bool) throws -> Data {
            let renderer = ImageRenderer(content: Card(named: named, drawingGroup: drawingGroup))
            return try XCTUnwrap(renderer.uiImage?.pngData())
        }
        let nothing = try XCTUnwrap(ImageRenderer(content: Color.clear.frame(width: 200, height: 100)).uiImage?.pngData())
        for drawingGroup in [false, true] {
            let without = try picture(named: false, drawingGroup: drawingGroup)
            XCTAssertNotEqual(without, nothing, "precondition: there is something in the picture")
            XCTAssertEqual(try picture(named: true, drawingGroup: drawingGroup), without, "drawingGroup: \(drawingGroup)")
        }
    }

    private func markers(in view: UIView) -> [UIView] {
        (String(describing: type(of: view)) == "ScreenMarker" ? [view] : []) + view.subviews.flatMap(markers)
    }

    private func find<Kind: UIView>(_ kind: Kind.Type, in view: UIView?) -> Kind? {
        (view as? Kind) ?? view?.subviews.lazy.compactMap { self.find(kind, in: $0) }.first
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

/// Three pages, in a page view controller of the app's own class.
private final class Steps: NSObject, UIPageViewControllerDataSource {
    private final class StepsViewController: UIPageViewController {}

    let carousel: UIPageViewController = StepsViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
    private let pages: [UIViewController]

    init(_ page: (Int) -> AnyView) {
        pages = (1...3).map { UIHostingController(rootView: page($0)) }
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
    let transition: AnyTransition

    var body: some View {
        VStack {
            if !model.inner {
                Text("Sign in")
            } else if stack {
                NavigationStack { Text("The fights").navigationTitle("Anna's fights").catchdevScreen("Fights") }
                    .transition(transition)
            } else {
                Text("The fights").frame(maxWidth: .infinity).catchdevScreen("Fights").transition(transition)
            }
        }
    }
}

private struct Menu: View {
    @ObservedObject var model: Model
    let closed: CGSize

    var body: some View {
        ZStack(alignment: .leading) {
            Text("The fights").frame(maxWidth: .infinity, maxHeight: .infinity)
            Text("The menu").frame(width: 280).frame(maxHeight: .infinity)
                .catchdevScreen("Menu")
                .offset(model.inner ? .zero : closed)
        }
        .catchdevScreen("Outer")
    }
}

private struct Pager: View {
    let isLazy: Bool
    /// How much of the screen's width a page takes.
    let part: CGFloat

    var body: some View {
        GeometryReader { screen in
            ScrollView(.horizontal) {
                if isLazy {
                    LazyHStack(spacing: 0) { pages(screen.size) }
                } else {
                    HStack(spacing: 0) { pages(screen.size) }
                }
            }
        }
    }

    private func pages(_ size: CGSize) -> some View {
        ForEach(0..<3) { page in
            Text("Page \(page)").frame(width: size.width * part, height: size.height).catchdevScreen("Page \(page)")
        }
    }
}

private struct LongText: View {
    @ObservedObject var model: Model

    var body: some View {
        text.sheet(isPresented: $model.sheet) { text.presentationDetents([.height(150)]) }
    }

    private var text: some View {
        ScrollView {
            VStack { ForEach(0..<100) { Text("Paragraph \($0)") } }.frame(maxWidth: .infinity).catchdevScreen("Terms")
        }
        .catchdevScreen("Outer")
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

private struct AroundStacks: View {
    @ObservedObject var model: Model
    let transition: AnyTransition

    var body: some View {
        VStack {
            ForEach(0..<2) { tab in
                if tab == model.tab {
                    NavigationStack { Text("Tab \(tab)").navigationTitle("Title \(tab)") }.transition(transition)
                }
            }
            Divider()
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

private struct Card: View {
    let named: Bool
    let drawingGroup: Bool

    var body: some View {
        if drawingGroup { card.drawingGroup() } else { card }
    }

    @ViewBuilder private var card: some View {
        let text = Text("The main event").frame(width: 200, height: 100)
        if named { text.catchdevScreen("Card") } else { text }
    }
}

/// Something of UIKit's that takes every touch it gets.
private struct Behind: UIViewRepresentable {
    func makeUIView(context: Context) -> UIControl { UIControl() }
    func updateUIView(_ control: UIControl, context: Context) {}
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
