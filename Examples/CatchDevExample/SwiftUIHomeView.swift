import SwiftUI
import CatchDev

/// A screen written in SwiftUI, with the same manual trigger as the UIKit screens. Under
/// `-CatchDevSwiftUIHost` it is the app's whole window, so the UI tests can open the reporter
/// the way a SwiftUI app does: from a `Button`, over a hosting controller.
struct SwiftUIHomeView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("A SwiftUI screen")
                    .font(.headline)
                Button("Send feedback") {
                    CatchDev.presentReporter()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("example.swiftui.sendFeedback")
            }
            .navigationTitle("SwiftUI Home")
        }
    }
}

/// The root view controller of a SwiftUI window: a hosting controller, as `WindowGroup` makes.
func makeSwiftUIRoot() -> UIViewController {
    UIHostingController(rootView: SwiftUIHomeView())
}
