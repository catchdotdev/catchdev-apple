import XCTest
@testable import CatchDev

/// The static entry points an app calls, on the shared instance they act on. The rest of
/// this suite drives instances of its own, which never pass through them.
///
/// The shared instance sends with the SDK's own session and queues in the SDK's real outbox
/// directory. So the server here is a listener on 127.0.0.1, and each test puts back what it
/// changed: the user, the areas, the capture switch, and an instance that is not started.
final class PublicAPITests: XCTestCase {
    private var servers: [LoopbackServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        super.tearDown()
    }

    /// Start the shared instance against a server on this machine that takes every report,
    /// and undo it when the test ends.
    private func startSharedInstance() throws -> LoopbackServer {
        let server = try LoopbackServer { _ in
            LoopbackServer.Response(status: 200, body: Data(#"{"id":"fb_shared"}"#.utf8))
        }
        servers.append(server)
        CatchDev.start(apiKey: "ck_public_api", endpoint: server.url)
        addTeardownBlock {
            CatchDev.setUser(id: nil, email: nil)
            // An endpoint `start` refuses is how an instance goes back to not started (it
            // logs that it did).
            CatchDev.start(apiKey: "", endpoint: URL(string: "http://not-started.invalid"))
            Self.removeOutboxDirectoriesIfEmpty()
        }
        return server
    }

    /// The delivered report took its outbox entry with it. Don't leave the empty folders the
    /// shared instance made in Application Support behind on the machine that ran the tests.
    private static func removeOutboxDirectoriesIfEmpty() {
        guard let outbox = FeedbackOutbox.defaultDirectory() else { return }
        let files = FileManager.default
        for directory in [outbox, outbox.deletingLastPathComponent()] {
            guard (try? files.contentsOfDirectory(atPath: directory.path))?.isEmpty == true else { return }
            try? files.removeItem(at: directory)
        }
    }

    /// Submit through the shared instance and return the report as the server received it.
    private func sendReport(_ message: String, to server: LoopbackServer) throws -> String {
        let delivered = expectation(description: "delivered")
        CatchDev.shared.submit(message: message, imageData: nil) { result in
            if case .success(.delivered) = result {} else {
                XCTFail("expected the report to be delivered, got \(result)")
            }
            delivered.fulfill()
        }
        wait(for: [delivered], timeout: 10)
        let report = try XCTUnwrap(
            server.requests.last { $0.path.hasSuffix("/feedback/report") }, "no report reached the server"
        )
        return String(decoding: report.body, as: UTF8.self)
    }

    /// `setUserEmail` is for an app that learns the email after it set the id (or never has an
    /// id to give). It must not forget the id, and `nil` takes the email away again.
    func testSetUserEmailChangesTheEmailAReportCarriesAndKeepsTheUserId() throws {
        let server = try startSharedInstance()
        CatchDev.setUser(id: "user-1", email: "first@example.test")

        CatchDev.setUserEmail("second@example.test")
        var body = try sendReport("after a new email", to: server)
        XCTAssertTrue(body.contains("name=\"userId\"\r\n\r\nuser-1\r\n"), "the id set earlier is kept")
        XCTAssertTrue(body.contains("name=\"email\"\r\n\r\nsecond@example.test\r\n"), "the new email is sent")
        XCTAssertFalse(body.contains("first@example.test"), "the old email is gone")

        CatchDev.setUserEmail(nil)
        body = try sendReport("after the email was cleared", to: server)
        XCTAssertTrue(body.contains("name=\"userId\"\r\n\r\nuser-1\r\n"), "clearing the email keeps the id too")
        XCTAssertFalse(body.contains("name=\"email\""), "no email is sent once it is cleared")
    }

    /// An app that names its users by its own id alone writes `setUser(id:)`, and its reports
    /// then carry no email address: not even one set before, since each call sets both values.
    func testSetUserWithOnlyAnIdSendsNoEmail() throws {
        let server = try startSharedInstance()
        CatchDev.setUser(id: "user-1", email: "before@example.test")

        CatchDev.setUser(id: "user-2")
        let body = try sendReport("with only an id", to: server)

        XCTAssertTrue(body.contains("name=\"userId\"\r\n\r\nuser-2\r\n"), "the id is sent")
        XCTAssertFalse(body.contains("name=\"email\""), "no email is sent")
        XCTAssertFalse(body.contains("before@example.test"), "the email set before is gone")
    }

    /// The SDK never watches an app's network traffic by itself. An app that wants its failed
    /// calls on a report switches the capture on and names them; until it does,
    /// `recordFailedRequest` keeps nothing, and a report says nothing about the network.
    func testFailedCallsTravelWithAReportOnlyOnceTheAppSwitchesTheCaptureOn() throws {
        let capture = CatchDevNetworkCapture.shared
        let saved = CatchDev.isNetworkCaptureEnabled
        capture.clear()
        addTeardownBlock {
            CatchDev.isNetworkCaptureEnabled = saved
            capture.clear()
        }
        let server = try startSharedInstance()
        let call = "https://api.example.test/orders/7?token=secret"

        CatchDev.isNetworkCaptureEnabled = false
        CatchDev.recordFailedRequest(method: "get", url: call, status: 500)
        XCTAssertEqual(capture.snapshot(), [], "nothing is kept while the capture is off")
        XCTAssertFalse(try sendReport("capture off", to: server).contains("catchdev.failedRequests"))

        CatchDev.isNetworkCaptureEnabled = true
        CatchDev.recordFailedRequest(method: "get", url: call, status: 500)
        XCTAssertEqual(
            capture.snapshot(),
            [FailedRequest(method: "GET", url: "https://api.example.test/orders/7", status: 500)],
            "kept without its query string"
        )
        let body = try sendReport("capture on", to: server)
        XCTAssertTrue(body.contains("catchdev.failedRequests"), "the report carries the failed call")
        XCTAssertTrue(body.contains("orders"), "by its path")
        XCTAssertFalse(body.contains("secret"), "and never its query string")

        // Switched off again, what was recorded stays on the device.
        CatchDev.isNetworkCaptureEnabled = false
        XCTAssertFalse(try sendReport("capture off again", to: server).contains("catchdev.failedRequests"))
    }

    /// The Area picker offers what the app lists, in its order. A blank entry would be a row
    /// nobody can read, and an empty list is how an app says it wants no Area field.
    func testAreasAreTheAppsOwnListWithoutBlankEntries() {
        let saved = CatchDev.areas
        defer { CatchDev.areas = saved }
        XCTAssertEqual(CatchDev.defaultAreas, ["Login", "Payments", "Performance", "Other"])

        CatchDev.areas = ["Checkout", "", "Search", "  \n", "Profile"]
        XCTAssertEqual(CatchDev.areas, ["Checkout", "Search", "Profile"])

        CatchDev.areas = []
        XCTAssertEqual(CatchDev.areas, [], "an empty list stays empty: it is not replaced by the defaults")
    }

    /// Screen recording is offered only when the app turns it on: nobody has run it on a real
    /// iPhone yet, so the reporter offers Screenshot and Attach until then.
    func testScreenRecordingIsOffUnlessTheAppTurnsItOn() {
        XCTAssertFalse(CatchDev.isScreenRecordingEnabled, "off is the default")
        defer { CatchDev.isScreenRecordingEnabled = false }
        CatchDev.isScreenRecordingEnabled = true
        XCTAssertTrue(CatchDev.isScreenRecordingEnabled)
        CatchDev.isScreenRecordingEnabled = false
        XCTAssertFalse(CatchDev.isScreenRecordingEnabled)
    }
}
