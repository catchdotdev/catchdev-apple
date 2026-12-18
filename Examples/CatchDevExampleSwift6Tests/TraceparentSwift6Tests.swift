import CatchDev
import Foundation
import XCTest

/// The README's way to send the trace with a request, as an app writes it in the Swift 6 language
/// mode, where requests are made off the main actor: in an actor of the app's own. That this
/// compiles is the test.
@MainActor
final class TraceparentSwift6Tests: XCTestCase {
    func testTheReadmesExampleWorksOffTheMainActorInTheSwift6LanguageMode() async throws {
        let header = await APIClient().traceparentOfARequest()
        let traceparent = try XCTUnwrap(header)
        XCTAssertNotNil(traceparent.range(of: "^00-[0-9a-f]{32}-[0-9a-f]{16}-01$", options: .regularExpression))
        XCTAssertTrue(CatchDev.traceparent(sampled: false).hasSuffix("-00"))
    }
}

/// Where an app builds its requests to its own server.
private actor APIClient {
    func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(CatchDev.traceparent(), forHTTPHeaderField: "traceparent")
        return request
    }

    func traceparentOfARequest() -> String? {
        request(for: URL(string: "https://api.example.com/cart")!).value(forHTTPHeaderField: "traceparent")
    }
}
