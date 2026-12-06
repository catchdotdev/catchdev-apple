import CatchDev
import SwiftUI
import UIKit
import XCTest

/// The ways to name a screen that the README shows, as an app writes them in the Swift 6 language
/// mode. (Every other target here is in Swift 5 mode.) That this compiles is the test: until 0.1.8
/// the first one didn't.
@MainActor
final class ScreenNamingSwift6Tests: XCTestCase {
    func testTheReadmesExamplesWorkInTheSwift6LanguageMode() {
        XCTAssertEqual(CheckoutViewController().catchdevScreenName, "Checkout")

        let checkout = CheckoutStepViewController()
        checkout.beginAppearanceTransition(true, animated: false)
        checkout.endAppearanceTransition()
        XCTAssertNotNil(UIHostingController(rootView: OrderView()).view)
    }
}

private final class CheckoutViewController: UIViewController {}

extension CheckoutViewController: CatchDevScreenNaming {
    var catchdevScreenName: String? { "Checkout" }
}

private final class CheckoutStepViewController: UIViewController {
    private let step = 1

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        CatchDev.setScreen("Checkout: \(step)")
    }
}

private struct OrderView: View {
    var body: some View {
        Text("Order")
            .navigationTitle("Ana")
            .catchdevScreen("Order")
    }
}
