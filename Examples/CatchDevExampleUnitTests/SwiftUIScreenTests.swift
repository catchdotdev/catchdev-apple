import Combine
import SwiftUI
import XCTest
@_spi(CatchDevTesting) import CatchDev

/// What a SwiftUI app's screens are called when the app does nothing: in a report, whose presenter
/// is the window's hosting controller on every screen, and in the trail.
final class SwiftUIScreenTests: ScreenTestCase {
    private let model = Model()

    func testAPushedScreenIsCalledByItsTitle() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Stack(model: model))
        assertScreen("Home", trail: ["Home"])

        model.path = [.titled]
        assertScreen("Fight card", trail: ["Home", "Fight card"])
        model.path = [.titled, .untitled]
        assertScreen("Unnamed SwiftUI screen", trail: ["Home", "Fight card", "Unnamed SwiftUI screen"])

        model.path = []
        assertScreen("Home", trail: ["Home", "Fight card", "Unnamed SwiftUI screen", "Home"])
    }

    func testATabIsCalledByItsTitleOrElseItsLabel() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Tabs(model: model))
        assertScreen("Home", trail: ["Home"])

        model.tab = 1 // no NavigationStack
        assertScreen("Profile", trail: ["Home", "Profile"])
        model.tab = 2 // a NavigationStack whose first screen has no title
        assertScreen("Settings", trail: ["Home", "Profile", "Settings"])
        model.settingsPath = [.untitled]
        assertScreen("Unnamed SwiftUI screen", trail: ["Home", "Profile", "Settings", "Unnamed SwiftUI screen"])

        model.tab = 0
        assertScreen("Home", trail: ["Home", "Profile", "Settings", "Unnamed SwiftUI screen", "Home"])
    }

    /// Not by the view that holds the tabs, which is the same for all of them.
    func testATabWithNothingButAnImageHasNoName() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        model.tab = 3
        show(Tabs(model: model))
        assertScreen("Unnamed SwiftUI screen", trail: ["Unnamed SwiftUI screen"])
    }

    /// On a phone, the fifth tab and those after it are pages of a list that is called "More".
    func testATabUnderMoreIsCalledByItsLabel() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(ManyTabs(model: model))
        assertScreen("Tab 0", trail: ["Tab 0"])
        model.tab = 5 // a NavigationStack
        assertScreen("Tab 5", trail: ["Tab 0", "Tab 5"])
        model.tab = 6
        assertScreen("Tab 6", trail: ["Tab 0", "Tab 5", "Tab 6"])
    }

    /// A menu of the app's own, with a stack in it, is there all the time: left of the window, or
    /// with no width. It is the screen when it is open.
    func testAMenuIsTheScreenOnlyWhenItIsOpen() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        for narrow in [false, true] {
            model.path = []
            model.menu = false
            show(Drawer(model: model, narrow: narrow))
            assertScreen("Home", trail: ["Home"])
            model.path = [.titled]
            assertScreen("Fight card", trail: ["Home", "Fight card"])
            model.menu = true
            spin(until: { self.screenOfAReport == "Menu" })
            XCTAssertEqual(screenOfAReport, "Menu")
        }
    }

    /// `NavigationView`, which apps have that still run on iOS 15. It is a split view unless the app
    /// wants a stack, and its second page has the title of the first one around it.
    @available(iOS, deprecated: 16)
    func testAPageOfANavigationViewIsNotCalledByTheOneBeforeIt() {
        show(OldStack(model: model))
        assertScreen("Home", trail: ["Home"])
        model.pushed = true
        assertScreen("Order", trail: ["Home", "Order"])
        model.pushedOn = true
        assertScreen("Unnamed SwiftUI screen", trail: ["Home", "Order", "Unnamed SwiftUI screen"])
    }

    /// An inspector puts a split view inside the page that has the title.
    func testAPageWithAnInspectorIsCalledByItsTitle() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("there are no inspectors") }
        show(Inspected(model: model))
        assertScreen("Home", trail: ["Home"])
        model.path = [.titled]
        assertScreen("Fight card", trail: ["Home", "Fight card"])
    }

    /// On a phone, an inspector that opens is a sheet, with a stack inside.
    func testAnInspectorThatOpensIsOneScreen() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("there are no inspectors") }
        show(Inspected(model: model))
        assertScreen("Home", trail: ["Home"])
        model.inspector = true
        assertScreen("Unnamed SwiftUI screen", trail: ["Home", "Unnamed SwiftUI screen"])
        model.inspector = false
        assertScreen("Home", trail: ["Home", "Unnamed SwiftUI screen"])
    }

    /// On a phone its columns come one after the other.
    func testASplitViewIsCalledByTheColumnThatShows() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationSplitView") }
        show(Split(model: model))
        assertScreen("Fighters", trail: ["Fighters"])
        model.selection = "Anna"
        assertScreen("Anna", trail: ["Fighters", "Anna"])
        model.selection = nil
        assertScreen("Fighters", trail: ["Fighters", "Anna", "Fighters"])
    }

    /// On an iPad they are side by side. There the detail is the screen.
    func testASplitViewWithItsColumnsSideBySideIsCalledByItsDetail() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationSplitView") }
        model.selection = "Anna"
        let split = UIHostingController(rootView: Split(model: model))
        let shell = ShellViewController(split)
        shell.setOverrideTraitCollection(UITraitCollection(horizontalSizeClass: .regular), forChild: split)
        show(shell)
        spin(until: { self.screenOfAReport == "Anna" })
        XCTAssertEqual(screenOfAReport, "Anna")
    }

    func testASheetAndACoverAreScreensOfTheirOwn() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Stack(model: model))
        assertScreen("Home", trail: ["Home"])

        model.sheet = .titled
        assertScreen("Edit profile", trail: ["Home", "Edit profile"])
        // While it slides out, the screen is the one that the reporter would open over.
        model.sheet = nil
        spin(until: { self.window?.rootViewController?.presentedViewController?.isBeingDismissed == true })
        XCTAssertEqual(screenOfAReport, "Home")
        // That one never went away, so it isn't added again.
        assertScreen("Home", trail: ["Home", "Edit profile"])

        model.cover = true
        assertScreen("Welcome", trail: ["Home", "Edit profile", "Welcome"])
        model.cover = false
        assertScreen("Home", trail: ["Home", "Edit profile", "Welcome"])
    }

    /// A pushed page without a title is called by the app's own view, whether it is pushed as a view
    /// or for a value. (When a `switch` on the value decides, iOS only tells which views it can be:
    /// the untitled page above.) The first page doesn't tell its view, so it is called by the one that
    /// the stack is in.
    func testAPageWithoutATitleIsCalledByTheAppsView() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        let model = ShopModel()
        show(Shop(model: model))
        assertScreen("Shop", trail: ["Shop"])
        model.pushed = true
        assertScreen("Filters", trail: ["Shop", "Filters"])
        model.pushed = false
        assertScreen("Shop", trail: ["Shop", "Filters", "Shop"])
        model.values.append(Fighter())
        assertScreen("FighterView", trail: ["Shop", "Filters", "Shop", "FighterView"])
        model.values.append([Fighter()])
        assertScreen("TeamView", trail: ["Shop", "Filters", "Shop", "FighterView", "TeamView"])
        model.values.append(Pair(one: Fighter(), other: Fighter()))
        assertScreen("CompareView", trail: ["Shop", "Filters", "Shop", "FighterView", "TeamView", "CompareView"])
    }

    /// With no title anywhere, a screen is called by the app's own view: the window's, and what a
    /// sheet, a cover and a popover show. SwiftUI puts those in an `AnyView`.
    func testAScreenWithoutATitleIsCalledByTheAppsView() {
        show(Plain(model: model))
        assertScreen("Plain", trail: ["Plain"])
        model.sheet = .form
        assertScreen("EditProfile", trail: ["Plain", "EditProfile"])
        model.sheet = nil
        assertScreen("Plain", trail: ["Plain", "EditProfile"])
        model.cover = true
        assertScreen("Onboarding", trail: ["Plain", "EditProfile", "Onboarding"])
        model.cover = false
        assertScreen("Plain", trail: ["Plain", "EditProfile", "Onboarding"])
        model.popover = true
        assertScreen("Filters", trail: ["Plain", "EditProfile", "Onboarding", "Filters"])
        model.popover = false
        assertScreen("Plain", trail: ["Plain", "EditProfile", "Onboarding", "Filters"])
    }

    /// ... and when nothing in it is the app's own view, it says that it has no name.
    func testASheetWithNothingOfTheAppsInItSaysSo() {
        show(Plain(model: model))
        assertScreen("Plain", trail: ["Plain"])
        model.sheet = .text
        assertScreen("Unnamed SwiftUI screen", trail: ["Plain", "Unnamed SwiftUI screen"])
    }

    /// So it does for two of them under each other, of which neither is the screen. Around a stack
    /// that is written in place, it is called by the stack's first view.
    func testASheetThatIsWrittenInPlaceIsCalledByTheOneViewOfTheAppsInIt() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Plain(model: model))
        assertScreen("Plain", trail: ["Plain"])
        model.sheet = .two
        assertScreen("Unnamed SwiftUI screen", trail: ["Plain", "Unnamed SwiftUI screen"])
        model.sheet = nil
        assertScreen("Plain", trail: ["Plain", "Unnamed SwiftUI screen"])
        model.sheet = .stack
        assertScreen("EditProfile", trail: ["Plain", "Unnamed SwiftUI screen", "EditProfile"])
    }

    /// What else can be written in place. (No window is needed to ask: the types are the same.)
    func testTheAppsViewIsFoundAmongSwiftUIsOwn() {
        func assertName<Screen: View>(_ name: String, of screen: Screen, line: UInt = #line) {
            XCTAssertEqual(ScreenName.resolve(UIHostingController(rootView: AnyView(screen))), name, line: line)
        }
        assertName("EditProfile", of: VStack { EditProfile(); Spacer() })
        assertName("EditProfile", of: ZStack { Color.black.ignoresSafeArea(); EditProfile().padding() })
        assertName("EditProfile", of: ScrollView { HStack { Text("Edit"); Spacer() }; EditProfile() })
        assertName("EditProfile", of: EditProfile().overlay { Filters() }.environmentObject(model))
        assertName("EditProfile", of: EditProfile().onReceive(Just(1)) { _ in })
        if #available(iOS 16, *) {
            assertName("EditProfile", of: AnyLayout(HStackLayout()) { EditProfile() })
        }
        assertName("Themed", of: Themed { EditProfile() })

        let none = "Unnamed SwiftUI screen"
        assertName(none, of: VStack { HStack { Filters(); Spacer() }; EditProfile() })
        assertName(none, of: ScrollView { VStack { Filters(); EditProfile() } })
        // Any view can be in these, so the one beside them isn't the only one.
        assertName(none, of: VStack { EditProfile(); List { Text("A row") } })
        assertName(none, of: VStack { EditProfile(); AnyView(Filters()) })
        assertName(none, of: VStack { EditProfile(); if model.alert { Filters() } else { Text("None") } })
    }

    /// An alert over a SwiftUI screen is not a screen.
    func testAnAlertLeavesTheScreenItsName() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Stack(model: model))
        assertScreen("Home", trail: ["Home"])
        model.alert = true
        spin(until: { self.window?.rootViewController?.presentedViewController != nil })
        XCTAssertNotNil(window?.rootViewController?.presentedViewController, "precondition: the alert is up")
        assertScreen("Home", trail: ["Home"])
        model.alert = false
        spin(until: { self.window?.rootViewController?.presentedViewController == nil })
        assertScreen("Home", trail: ["Home"])
    }

    /// Neither is the search field, which UIKit presents over the page it is in.
    func testASearchLeavesTheScreenItsName() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Searchable())
        assertScreen("Home", trail: ["Home"])
        let page = try XCTUnwrap(UIApplication.cdv_showingScreen())
        let field = try XCTUnwrap(searchField(in: window))
        field.becomeFirstResponder()
        spin(until: { page.presentedViewController != nil })
        XCTAssertNotNil(page.presentedViewController, "precondition: the search is up")
        assertScreen("Home", trail: ["Home"])
        field.resignFirstResponder()
    }

    /// A UIKit app with SwiftUI in it: a hosting controller it pushes is a screen, and one inside
    /// a view controller of its own is a part of that screen.
    func testInAUIKitAppAPushedHostingControllerIsAScreenAndAnEmbeddedOneIsNot() {
        let shell = ShellViewController(UIHostingController(rootView: Plain(model: model)))
        let navigation = UINavigationController(rootViewController: shell)
        show(navigation)
        assertScreen("ShellViewController", trail: ["ShellViewController"])

        navigation.pushViewController(UIHostingController(rootView: Plain(model: model)), animated: true)
        assertScreen("Plain", trail: ["ShellViewController", "Plain"])
        navigation.pushViewController(UIHostingController(rootView: Plain(model: model).navigationTitle("Profile")), animated: true)
        assertScreen("Profile", trail: ["ShellViewController", "Plain", "Profile"])
    }

    /// Neither is one whose view the app puts somewhere by itself, such as in a cell.
    func testAHostingControllerThatOnlyLendsItsViewIsNotAScreen() {
        show(BorrowingViewController(UIHostingController(rootView: Plain(model: model))))
        assertScreen("BorrowingViewController", trail: ["BorrowingViewController"])
    }

    /// A SwiftUI app whose window is a view controller of its own, with everything inside it.
    func testAStackInsideAViewControllerOfTheAppsIsLookedInto() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(ShellViewController(UIHostingController(rootView: Stack(model: model))))
        assertScreen("Home", trail: ["ShellViewController", "Home"])
        model.path = [.titled]
        assertScreen("Fight card", trail: ["ShellViewController", "Home", "Fight card"])
    }

    /// The same with UIKit's navigation controller: an app that moves to SwiftUI page by page.
    func testAPageOfANavigationControllerInsideAViewControllerOfTheAppsIsFound() {
        let navigation = UINavigationController(rootViewController: UIHostingController(rootView: Filters()))
        show(ShellViewController(navigation))
        assertScreen("Filters", trail: ["ShellViewController", "Filters"])
        navigation.pushViewController(UIHostingController(rootView: Filters().catchdevScreen("Results")), animated: true)
        assertScreen("Results", trail: ["ShellViewController", "Filters", "Results"])
    }

    /// The other way round: a SwiftUI app with UIKit's navigation controller in it. A page that is of
    /// a class of the system's, such as a photo picker's, says nothing: the app's view around it does.
    func testAPageOfANavigationControllerInsideASwiftUIAppIsFound() {
        let navigation = UINavigationController(rootViewController: MapViewController())
        show(OldScreens(navigation: navigation))
        assertScreen("MapViewController", trail: ["MapViewController"])
        navigation.pushViewController(VenueViewController(), animated: true)
        assertScreen("VenueViewController", trail: ["MapViewController", "VenueViewController"])
        navigation.pushViewController(UIViewController(), animated: true)
        assertScreen("OldScreens", trail: ["MapViewController", "VenueViewController"])
    }

    /// A sheet that covers little of the window is a screen.
    func testASmallSheetIsAScreen() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no presentationDetents") }
        show(Plain(model: model))
        assertScreen("Plain", trail: ["Plain"])
        model.sheet = .small
        assertScreen("Filters", trail: ["Plain", "Filters"])
    }

    /// A carousel of photos, which SwiftUI apps have had from UIKit, is a part of the screen it is in.
    /// So are its pages, however many the user turns.
    func testACarouselIsAPartOfTheScreenItIsIn() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        let carousel = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        let turn = { carousel.setViewControllers([UIHostingController(rootView: Photo())], direction: .forward, animated: false) }
        turn()
        show(NavigationStack { Carousel(pages: carousel).navigationTitle("Product") })
        assertScreen("Product", trail: ["Product"])
        turn()
        assertScreen("Product", trail: ["Product"])
    }

    /// A hosting controller class of the app's own is in the trail wherever it is, as any other view
    /// controller of the app's. (Before, SwiftUI's own were never in it.)
    func testAHostingControllerOfTheAppsOwnIsInTheTrailEvenInsideAnother() {
        show(ShellViewController(PlainHostingController(rootView: Plain(model: model))))
        assertScreen("ShellViewController", trail: ["ShellViewController", "PlainHostingController"])
    }

    /// ... also around a stack, in which the page that shows is the screen of a report.
    func testAHostingControllerOfTheAppsOwnAroundAStackIsInTheTrailToo() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(StackHostingController(rootView: Stack(model: model)))
        assertScreen("Home", trail: ["StackHostingController", "Home"])
    }

    /// Libraries reach UIKit from SwiftUI with an empty view controller in the background. Those
    /// aren't screens. One of the app's that has something to show is, as it always was.
    func testInsideASwiftUIScreenAViewControllerWithNothingToSeeIsNotInTheTrail() {
        show(Embedding())
        assertScreen("Embedding", trail: ["Embedding", "MapViewController"])
    }

    /// ... under its own name, also when the screen has one.
    func testAViewControllerInsideANamedScreenKeepsItsOwnName() {
        show(Embedding().catchdevScreen("Venue"))
        assertScreen("Venue", trail: ["Venue", "MapViewController"])
    }

    /// `setScreen` in a SwiftUI app names the page that is showing, and only that one.
    func testSetScreenNamesThePageThatIsShowing() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("iOS 15 has no NavigationStack") }
        show(Stack(model: model))
        assertScreen("Home", trail: ["Home"])
        model.path = [.titled]
        assertScreen("Fight card", trail: ["Home", "Fight card"])
        CatchDev.setScreen("Round 1")
        assertScreen("Round 1", trail: ["Home", "Fight card", "Round 1"])
        model.path = []
        assertScreen("Home", trail: ["Home", "Fight card", "Round 1", "Home"])
    }
}

private final class Model: ObservableObject {
    enum Sheet: String, Identifiable {
        case titled, form, text, two, stack, small
        var id: String { rawValue }
    }

    @Published var path: [Page] = []
    @Published var settingsPath: [Page] = []
    @Published var pushed = false
    @Published var pushedOn = false
    @Published var selection: String?
    @Published var tab = 0
    @Published var sheet: Sheet?
    @Published var cover = false
    @Published var popover = false
    @Published var alert = false
    @Published var inspector = false
    @Published var menu = false
}

/// A stack's path that holds values of several types, which iOS 15 doesn't have. The path is
/// stored as `Any`: a class with a stored property of an iOS 16 type crashes iOS 15 as the test
/// runner loads it, and it loads every class, whether a test makes one or not.
private final class ShopModel: ObservableObject {
    @Published var pushed = false
    @Published private var path: Any?

    @available(iOS 16, *)
    var values: NavigationPath {
        get { path as? NavigationPath ?? NavigationPath() }
        set { path = newValue }
    }
}

private enum Page { case titled, untitled }
private struct Fighter: Hashable {}
private struct Pair<One: Hashable, Other: Hashable>: Hashable {
    let one: One
    let other: Other
}

@available(iOS 16, *)
private struct Pages: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: Page.self) { page in
            switch page {
            case .titled: Text("A fight").navigationTitle("Fight card")
            case .untitled: Filters()
            }
        }
    }
}

@available(iOS 16, *)
private struct Stack: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationStack(path: $model.path) {
            Text("The home screen")
                .navigationTitle("Home")
                .modifier(Pages())
        }
        .sheet(item: $model.sheet) { _ in NavigationStack { EditProfile().navigationTitle("Edit profile") } }
        .fullScreenCover(isPresented: $model.cover) { NavigationStack { Onboarding().navigationTitle("Welcome") } }
        .alert("Delete this?", isPresented: $model.alert) { Button("OK") {} }
    }
}

@available(iOS 16, *)
private struct Shop: View {
    @ObservedObject var model: ShopModel

    var body: some View {
        NavigationStack(path: $model.values) {
            Text("The shop")
                .navigationDestination(isPresented: $model.pushed) { Filters() }
                .navigationDestination(for: Fighter.self) { _ in FighterView() }
                .navigationDestination(for: [Fighter].self) { _ in TeamView() }
                .navigationDestination(for: Pair<Fighter, Fighter>.self) { _ in CompareView() }
        }
    }
}

private struct FighterView: View {
    var body: some View { Text("A fighter") }
}

private struct TeamView: View {
    var body: some View { Text("A team") }
}

private struct CompareView: View {
    var body: some View { Text("Two fighters") }
}

@available(iOS, deprecated: 16)
private struct OldStack: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationView {
            NavigationLink("To the order", isActive: $model.pushed) {
                NavigationLink("On", isActive: $model.pushedOn) { Text("No title") }
                    .navigationTitle("Order")
            }
            .navigationTitle("Home")
        }
    }
}

@available(iOS 16, *)
private struct Drawer: View {
    @ObservedObject var model: Model
    /// Closed by having no width, and not by waiting beside the window.
    let narrow: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            Stack(model: model)
            NavigationStack { Text("The menu").navigationTitle("Menu") }
                .frame(width: model.menu || !narrow ? 280 : 0)
                .offset(x: model.menu || narrow ? 0 : -300)
        }
    }
}

@available(iOS 16, *)
private struct Tabs: View {
    @ObservedObject var model: Model

    var body: some View {
        TabView(selection: $model.tab) {
            Stack(model: model)
                .tabItem { Label("Fights", systemImage: "list.bullet") }
                .tag(0)
            Text("The profile")
                .tabItem { Label("Profile", systemImage: "person") }
                .tag(1)
            NavigationStack(path: $model.settingsPath) {
                Text("The settings")
                    .modifier(Pages())
            }
            .tabItem { Label("Settings", systemImage: "gear") }
            .tag(2)
            Text("The help")
                .tabItem { Image(systemName: "questionmark") }
                .tag(3)
        }
    }
}

@available(iOS 16, *)
private struct ManyTabs: View {
    @ObservedObject var model: Model

    var body: some View {
        TabView(selection: $model.tab) {
            ForEach(0..<7) { tab in
                Group {
                    if tab == 5 { NavigationStack { Text("In a stack") } } else { Text("In no stack") }
                }
                .tabItem { Label("Tab \(tab)", systemImage: "star") }
                .tag(tab)
            }
        }
    }
}

@available(iOS 17, *)
private struct Inspected: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationStack(path: $model.path) {
            Text("The home screen")
                .navigationTitle("Home")
                .inspector(isPresented: $model.inspector) { Filters() }
                .navigationDestination(for: Page.self) { _ in
                    Text("A fight")
                        .navigationTitle("Fight card")
                        .inspector(isPresented: .constant(false)) { Filters() }
                }
        }
    }
}

@available(iOS 16, *)
private struct Split: View {
    @ObservedObject var model: Model

    var body: some View {
        NavigationSplitView {
            List(["Anna", "Bea"], id: \.self, selection: $model.selection) { Text($0) }
                .navigationTitle("Fighters")
        } detail: {
            Text("A fighter").navigationTitle(model.selection ?? "Nobody")
        }
    }
}

private struct Plain: View {
    @ObservedObject var model: Model

    var body: some View {
        Text("No stack")
            .sheet(isPresented: shows(.form)) { EditProfile().padding() }
            .background(Color.clear.sheet(isPresented: shows(.text)) { Text("Nothing of the app's") })
            .background(Color.clear.sheet(isPresented: shows(.two)) { VStack { Filters(); EditProfile() } })
            .background(newerSheets)
            .fullScreenCover(isPresented: $model.cover) { Onboarding() }
            .popover(isPresented: $model.popover) { Filters() }
    }

    /// A stack in a sheet, and a sheet of a height of its own, are iOS 16's.
    @ViewBuilder private var newerSheets: some View {
        if #available(iOS 16, *) {
            Color.clear
                .background(Color.clear.sheet(isPresented: shows(.stack)) { NavigationStack { EditProfile() } })
                .background(Color.clear.sheet(isPresented: shows(.small)) { Filters().presentationDetents([.height(100)]) })
        }
    }

    private func shows(_ sheet: Model.Sheet) -> Binding<Bool> {
        Binding(get: { model.sheet == sheet }, set: { if !$0 { model.sheet = nil } })
    }
}

private struct EditProfile: View {
    var body: some View { Text("A form") }
}

private struct Onboarding: View {
    var body: some View { Text("Welcome") }
}

private struct Filters: View {
    var body: some View { Text("The filters") }
}

private struct Themed<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { content.tint(.red) }
}

@available(iOS 16, *)
private struct Searchable: View {
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(0..<30) { Text("Row \($0)") }
                .navigationTitle("Home")
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        }
    }
}

private func searchField(in view: UIView?) -> UISearchTextField? {
    (view as? UISearchTextField) ?? view?.subviews.lazy.compactMap(searchField).first
}

private final class PlainHostingController: UIHostingController<Plain> {}
@available(iOS 16, *)
private final class StackHostingController: UIHostingController<Stack> {}

private struct Embedding: View {
    var body: some View {
        Embedded<MapViewController>()
            .background(Embedded<ReachingViewController>().frame(width: 0, height: 0))
    }
}

private struct Embedded<Controller: UIViewController>: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
}

private struct OldScreens: UIViewControllerRepresentable {
    let navigation: UINavigationController
    func makeUIViewController(context: Context) -> UINavigationController { navigation }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

struct Carousel: UIViewControllerRepresentable {
    let pages: UIPageViewController
    func makeUIViewController(context: Context) -> UIPageViewController { pages }
    func updateUIViewController(_ pages: UIPageViewController, context: Context) {}
}

private struct Photo: View {
    var body: some View { Text("A photo") }
}

private final class MapViewController: UIViewController {}
private final class VenueViewController: UIViewController {}
private final class ReachingViewController: UIViewController {}

/// A view controller of the app's that shows another one's view, and only that.
private final class BorrowingViewController: UIViewController {
    private let lender: UIViewController

    init(_ lender: UIViewController) {
        self.lender = lender
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        lender.view.frame = view.bounds
        view.addSubview(lender.view)
    }
}

/// A view controller of the app's that holds one other.
final class ShellViewController: UIViewController {
    private let content: UIViewController

    init(_ content: UIViewController) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
    }
}
