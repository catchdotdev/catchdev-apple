import CatchDev
import SwiftUI
import UIKit
import XCTest

/// The ways to mask a view and to name the user that the README shows, as an app writes them in the
/// Swift 6 language mode. That this compiles is the test.
@MainActor
final class ScreenshotMaskSwift6Tests: XCTestCase {
    func testTheReadmesExamplesWorkInTheSwift6LanguageMode() {
        let messages = MessagesViewController()
        messages.loadViewIfNeeded()
        messages.unmaskMessages()
        XCTAssertNotNil(UIHostingController(rootView: MessageList(isPrivate: true)).view)

        CatchDev.setUser(id: "user-1")
        CatchDev.setUser(id: nil, email: nil)
    }
}

private final class MessagesViewController: UIViewController {
    private let messageList = UITableView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(messageList)
        CatchDev.mask(messageList)
    }

    func unmaskMessages() {
        CatchDev.unmask(messageList)
    }
}

private struct MessageList: View {
    let isPrivate: Bool

    var body: some View {
        List {
            Text("See you at seven")
                .catchdevMask()
            Text("Kiln Coffee, Old Town")
                .catchdevMask(isPrivate)
        }
    }
}
