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

        let round = RoundViewController()
        round.beginAppearanceTransition(true, animated: false)
        round.endAppearanceTransition()
        XCTAssertNotNil(UIHostingController(rootView: FightCardView()).view)
    }
}

private final class CheckoutViewController: UIViewController {}

extension CheckoutViewController: CatchDevScreenNaming {
    var catchdevScreenName: String? { "Checkout" }
}

private final class RoundViewController: UIViewController {
    private let round = 1

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        CatchDev.setScreen("Round \(round)")
    }
}

private struct FightCardView: View {
    var body: some View {
        Text("Fight card")
            .catchdevScreen("Fight card")
    }
}
