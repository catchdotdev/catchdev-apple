import SwiftUI
import CatchDev

/// A small app written in SwiftUI, with the same manual trigger as the UIKit screens. Under
/// `-CatchDevSwiftUIHost` it is the app's whole window, so the UI tests can open the reporter
/// the way a SwiftUI app does: from a `Button`, over a hosting controller. It has a screen of
/// each kind the SDK has to find a name for.
struct SwiftUIHomeView: View {
    @State private var showsSheet = false

    var body: some View {
        TabView {
            Stack {
                VStack(spacing: 16) {
                    Text("A SwiftUI screen")
                        .font(.headline)
                    Button("Send feedback") {
                        CatchDev.presentReporter()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("example.swiftui.sendFeedback")

                    NavigationLink("With a title") { SwiftUIDetailView().navigationTitle("Fight card") }
                    NavigationLink("Without a title") { SwiftUIDetailView() }
                    NavigationLink("With a name") { SwiftUIDetailView().catchdevScreen("Order") }
                    Button("A sheet") { showsSheet = true }
                }
                .navigationTitle("SwiftUI Home")
            }
            .sheet(isPresented: $showsSheet) {
                Stack { SwiftUIDetailView().navigationTitle("Edit profile") }
            }
            .tabItem { Label("Home", systemImage: "house") }

            SwiftUIRoundsView()
                .tabItem { Label("Rounds", systemImage: "list.number") }

            SwiftUIStepsView()
                .tabItem { Label("Steps", systemImage: "rectangle.split.3x1") }

            SwiftUIDetailView()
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

/// The same content on every screen but the first. Only what is around it differs.
private struct SwiftUIDetailView: View {
    @State private var taps = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The main event")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text("Five rounds, for the title. The card starts at nine, and the main event not before midnight.")
            Button("Tapped \(taps) times") { taps += 1 }
                .accessibilityIdentifier("example.swiftui.detail.tap")
        }
        .padding()
    }
}

/// Two screens inside one hosting controller, with a switcher of the app's own: no view controller
/// comes or goes when the user goes from one to the other, so only the app can say which it is.
private struct SwiftUIRoundsView: View {
    @State private var round = 1

    var body: some View {
        VStack {
            HStack {
                Button("Round 1") { withAnimation { round = 1 } }
                Button("Round 2") { withAnimation { round = 2 } }
            }
            if round == 1 {
                Text("The first round").catchdevScreen("Round 1")
            } else {
                Text("The second round").catchdevScreen("Round 2")
            }
        }
    }
}

/// UIKit's carousel, as SwiftUI apps still have it. Only the app can say which page is which step.
private struct SwiftUIStepsView: UIViewControllerRepresentable {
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
