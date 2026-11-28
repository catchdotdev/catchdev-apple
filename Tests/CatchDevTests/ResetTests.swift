import XCTest
@testable import CatchDev

/// `CatchDev.reset()`: what an app calls when its user signs out. Afterwards nothing of that
/// user is left in the SDK's memory or on disk, and nothing of theirs is sent any more.
final class ResetTests: RecordingBackendTestCase {
    private let endpoint = URL(string: "https://api.example.com")!

    func testResetForgetsTheUserTheirMetadataAndWhereTheyHaveBeen() throws {
        let sdk = makeSDK(outbox: FeedbackOutbox(directory: tempDirectory()))
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.setUser(id: "alice-id", email: "alice@example.com")
        sdk.setMetadata(["plan": "enterprise-alice"])
        sdk.setEnvironment("production")
        sdk.recordBreadcrumb(screen: "AliceInbox")
        CatchDevNetworkCapture.shared.record(method: "GET", url: "https://api.example.com/users/alice", status: 500)
        let alicesSession = SessionInfo.sessionId

        sdk.reset()

        XCTAssertNotEqual(SessionInfo.sessionId, alicesSession, "a new session: the next user's reports can't be linked to alice's")
        XCTAssertTrue(SessionInfo.sessionId.hasPrefix("ses_"))
        XCTAssertNil(sdk.currentUserId)
        XCTAssertEqual(sdk.breadcrumbCount, 0)
        XCTAssertTrue(CatchDevNetworkCapture.shared.snapshot().isEmpty)

        // The next person's report carries nothing of alice's — and still goes out: the SDK
        // stays started, with the same key and the app-level settings.
        guard case .success(.delivered) = submit(sdk, "from the next user") else {
            return XCTFail("the SDK should still be started after reset()")
        }
        let report = try XCTUnwrap(backend.reports.first)
        XCTAssertEqual(report.key, "ck")
        XCTAssertFalse(report.body.contains("alice"), "something of the previous user was sent: \(report.body)")
        XCTAssertFalse(report.body.contains("name=\"email\""))
        XCTAssertFalse(report.body.contains("name=\"userId\""))
        XCTAssertFalse(report.body.contains("catchdev.breadcrumbs"))
        XCTAssertTrue(report.body.contains("name=\"environment\"\r\n\r\nproduction"), "not the user's: kept")
        XCTAssertFalse(report.body.contains(alicesSession), "sent under alice's session id")
    }

    func testResetDeletesTheQueuedReportsAndTheyAreNeverSent() throws {
        let directory = tempDirectory()
        let outbox = FeedbackOutbox(directory: directory)
        let sdk = makeSDK(outbox: outbox)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        backend.offline = true
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.setUser(id: "alice-id", email: "alice@example.com")
        submit(sdk, "alice's first", blobs: [screenshot()])
        submit(sdk, "alice's second")
        waitForFlush(sdk)
        XCTAssertEqual(outbox.count, 2, "precondition: two reports waiting")

        sdk.reset()

        // Gone by the time reset() returns: no waiting above this line.
        XCTAssertEqual(outbox.count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        backend.offline = false
        sdk.flushPending()
        waitForFlush(sdk)
        XCTAssertEqual(backend.hits, [], "a purged report must never be sent")
        XCTAssertTrue(outcomes.isEmpty, "and it gets no onFeedbackSent: the app asked for it to be dropped")
    }

    /// The sign-out can come while a report is on its way: its first attachment is uploading.
    /// The request already on the wire finishes; nothing after it starts. In particular the
    /// report itself (the message, the email) is not posted.
    func testResetWhileAReportIsBeingSentStopsBeforeTheReportIsPosted() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)
        backend.onPut = { [weak sdk] in sdk?.reset() } // from inside the first PUT

        let outcome = submit(sdk, "being sent at sign-out", blobs: [screenshot(), screenshot()])

        guard case .failure(OutboxError.purged) = outcome else {
            return XCTFail("the submission was purged; expected that outcome, got \(outcome)")
        }
        waitForFlush(sdk)
        XCTAssertEqual(backend.uploads.count, 1, "the upload that was in flight; the second never starts")
        XCTAssertEqual(backend.reports, [], "the report must not be posted after reset()")
        XCTAssertEqual(outbox.count, 0, "and nothing is put back on disk")
        XCTAssertTrue(outcomes.isEmpty)
    }

    /// The same when it is a flush that is delivering: it stops, and it ends (a flush left
    /// "in progress" would block every later one).
    func testResetDuringAFlushStopsTheFlush() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        backend.offline = true
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        submit(sdk, "one", blobs: [screenshot()])
        submit(sdk, "two", blobs: [screenshot()])
        waitForFlush(sdk)
        backend.offline = false
        backend.onPut = { [weak sdk] in sdk?.reset() }

        sdk.flushPending()
        waitForFlush(sdk)

        XCTAssertFalse(sdk.isFlushInProgress)
        XCTAssertEqual(backend.uploads.count, 1)
        XCTAssertEqual(backend.reports, [])
        XCTAssertEqual(outbox.count, 0)

        // The SDK is still usable afterwards.
        guard case .success(.delivered) = submit(sdk, "after the reset") else {
            return XCTFail("a report submitted after reset() should be delivered")
        }
    }

    /// An app can call it before `start`, on its way to the sign-in screen: the outbox is on
    /// disk whether or not the SDK has been started in this launch.
    func testResetBeforeStartStillEmptiesTheOutbox() throws {
        let directory = tempDirectory()
        var left = FeedbackReport(message: "left by the last session")
        left.reportId = "left"
        try FeedbackOutbox(directory: directory).enqueue(left, blobs: [screenshot()])

        let outbox = FeedbackOutbox(directory: directory)
        let sdk = makeSDK(outbox: outbox) // a new launch; not started
        sdk.reset()

        XCTAssertEqual(outbox.count, 0)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)
        XCTAssertEqual(backend.hits, [])
    }

    func testResetWithoutAnOutboxOnlyClearsTheUser() {
        let sdk = makeSDK(outbox: nil)
        sdk.setUser(id: "alice-id", email: nil)
        sdk.reset()
        XCTAssertNil(sdk.currentUserId)
    }
}
