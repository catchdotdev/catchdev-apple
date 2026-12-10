import SwiftUI
import CatchDev

/// CafeFinder written in SwiftUI, with the same Send feedback button as the UIKit screens. Under
/// `-CatchDevSwiftUIHost` it is the app's whole window, so the UI tests can open the reporter the way
/// a SwiftUI app does: from a `Button`, over a hosting controller. It has a screen of each kind the
/// SDK has to find a name for.
struct SwiftUIHomeView: View {
    @State private var showsSheet = false

    var body: some View {
        TabView {
            Stack {
                VStack(spacing: 16) {
                    Text("Cafés near you")
                        .font(.headline)
                    Button("Send feedback") {
                        CatchDev.presentReporter()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("example.swiftui.sendFeedback")

                    NavigationLink("With a title") { CafeView().navigationTitle("Kiln Coffee") }
                    NavigationLink("Without a title") { CafeView() }
                    NavigationLink("With a name") { CafeView().catchdevScreen("Order") }
                    Button("A sheet") { showsSheet = true }
                }
                .navigationTitle("Nearby")
            }
            .sheet(isPresented: $showsSheet) {
                Stack { CafeView().navigationTitle("Edit profile") }
            }
            .tabItem { Label("Nearby", systemImage: "cup.and.saucer") }

            MenuView()
                .tabItem { Label("Menu", systemImage: "list.bullet") }

            StepsView()
                .tabItem { Label("Steps", systemImage: "rectangle.split.3x1") }

            ProfileView()
                .tabItem { Label("Profile", systemImage: "person") }
        }
    }
}

/// A NavigationStack, or on iOS 15, which has none, a NavigationView.
private struct Stack<Root: View>: View {
    @ViewBuilder let root: () -> Root

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack(root: root)
        } else {
            NavigationView(content: root).navigationViewStyle(.stack)
        }
    }
}

/// One café, on four screens that differ only in what is around it: a title, none, a name, a sheet.
private struct CafeView: View {
    @State private var flatWhites = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("On the menu today")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text("Flat white and cardamom buns, in Old Town. Open from seven, and the buns are gone by ten.")
            Button("Flat whites: \(flatWhites)") { flatWhites += 1 }
                .accessibilityIdentifier("example.swiftui.detail.tap")
        }
        .padding()
    }
}

/// The member's own tab. It has no title, so a report calls it by the tab's label. Her loyalty card
/// pays at the counter, so it is masked: a report's screenshot has a block where it is.
private struct ProfileView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ana")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text("Kiln Coffee and Moss & Bean are her favourites.")
            Text("Loyalty card CF 0473 8812")
                .font(.body.monospacedDigit())
                .catchdevMask()
        }
        .padding()
    }
}

/// Two screens inside one hosting controller, with a switcher of the app's own: no view controller
/// comes or goes when the user goes from one to the other, so only the app can say which it is.
private struct MenuView: View {
    @State private var showsFood = false

    var body: some View {
        VStack {
            HStack {
                Button("Drinks") { withAnimation { showsFood = false } }
                Button("Food") { withAnimation { showsFood = true } }
            }
            if showsFood {
                Text("Buns, toast and cake").catchdevScreen("Food")
            } else {
                Text("Coffee, tea and juice").catchdevScreen("Drinks")
            }
        }
    }
}

/// UIKit's carousel, as SwiftUI apps still have it. Only the app can say which page is which step.
private struct StepsView: UIViewControllerRepresentable {
    func makeCoordinator() -> Steps { Steps() }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let carousel = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        carousel.dataSource = context.coordinator
        carousel.setViewControllers([context.coordinator.pages[0]], direction: .forward, animated: false)
        return carousel
    }

    func updateUIViewController(_ carousel: UIPageViewController, context: Context) {}

    final class Steps: NSObject, UIPageViewControllerDataSource {
        let pages: [UIViewController] = (1...3).map { step in
            UIHostingController(rootView: Text("Step \(step) of 3").catchdevScreen("Step \(step)"))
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
}

/// The root view controller of a SwiftUI window: a hosting controller, as `WindowGroup` makes.
func makeSwiftUIRoot() -> UIViewController {
    UIHostingController(rootView: SwiftUIHomeView())
}
