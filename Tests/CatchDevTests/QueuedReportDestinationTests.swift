import XCTest
@testable import CatchDev

/// A queued report goes only where its author sent it.
///
/// The SDK can be started again with another key or endpoint while reports are still waiting in
/// the outbox: the user switched account or environment, or someone else signed in on a shared
/// device. Before this was pinned, the next flush sent every waiting report with whatever key
/// and endpoint were then current, so one tenant's report (message, email, screenshots) arrived
/// in another tenant's dashboard.
final class QueuedReportDestinationTests: RecordingBackendTestCase {
    private let endpointA = URL(string: "https://a.example.com")!
    private let endpointB = URL(string: "https://b.example.com")!

    private struct NotQueued: Error {
        let outcome: Result<CatchDev.SubmissionOutcome, Error>
    }

    /// Queue one report from "alice" under key A while offline, then come back online.
    private func queueUnderKeyA(_ sdk: CatchDev) throws -> String {
        backend.offline = true
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        sdk.setUser(id: "alice-id", email: "alice@example.com")
        let outcome = submit(sdk, "REPORT-FROM-TENANT-A", blobs: [screenshot()])
        guard case .success(.queued(let reportId)) = outcome else { throw NotQueued(outcome: outcome) }
        waitForFlush(sdk) // the flush `start` kicked off is over before the next `start`
        backend.offline = false
        return reportId
    }

    // MARK: - Another key, another endpoint

    /// The reproduction, as a test: queued under key A / endpoint A, then the app starts the
    /// SDK with key B / endpoint B.
    func testAReportQueuedUnderOneKeyIsNeverSentWithAnother() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        let reportId = try queueUnderKeyA(sdk)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }

        // Another tenant: a different account in the same app, or the next person on the device.
        sdk.setUser(id: "bob-id", email: "bob@example.com")
        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointB) // start() flushes the outbox
        waitForFlush(sdk)

        XCTAssertEqual(backend.hits, [], "nothing of tenant A's may be sent while the SDK runs for tenant B")
        XCTAssertNotNil(outbox.entry(reportId: reportId), "it stays queued")
        XCTAssertEqual(outbox.blobData(reportId: reportId, index: 0)?.count, 64, "with its screenshot")
        XCTAssertTrue(outcomes.isEmpty, "and it has no outcome yet")

        // Tenant B's own report goes to tenant B, and only that.
        guard case .success(.delivered) = submit(sdk, "REPORT-FROM-TENANT-B") else {
            return XCTFail("tenant B's own report should be delivered")
        }
        XCTAssertEqual(backend.reports.map(\.host), ["b.example.com"])
        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_b"])
        for hit in backend.hits {
            XCTAssertEqual(hit.host, "b.example.com")
            XCTAssertFalse(hit.body.contains("REPORT-FROM-TENANT-A"), "tenant A's message reached tenant B")
            XCTAssertFalse(hit.body.contains("alice"), "tenant A's user reached tenant B")
        }
        XCTAssertNotNil(outbox.entry(reportId: reportId), "still queued")

        // Tenant A is back: now it is delivered, to A, with A's key and A's user.
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        waitUntil("tenant A's report is delivered") { outbox.count == 0 && !sdk.isFlushInProgress }

        let delivered = try XCTUnwrap(backend.reports.last)
        XCTAssertEqual(delivered.host, "a.example.com")
        XCTAssertEqual(delivered.key, "ck_tenant_a")
        XCTAssertTrue(delivered.body.contains("REPORT-FROM-TENANT-A"))
        XCTAssertTrue(delivered.body.contains("name=\"email\"\r\n\r\nalice@example.com"), "as alice submitted it")
        XCTAssertTrue(delivered.body.contains("name=\"reportId\"\r\n\r\n\(reportId)"))
        let afterSwitchBack = backend.hits.drop { $0.host == "b.example.com" }
        XCTAssertTrue(afterSwitchBack.allSatisfy { $0.host != "b.example.com" }, "its upload went to A's side too")
        XCTAssertEqual(afterSwitchBack.filter { $0.path.hasSuffix("/upload-url") }.map(\.key), ["ck_tenant_a"])
    }

    /// Same key, another endpoint: staging and production, or two regions.
    func testAReportIsNotSentToAnotherEndpointWithTheSameKey() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        _ = try queueUnderKeyA(sdk)

        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointB)
        waitForFlush(sdk)

        XCTAssertEqual(backend.hits, [])
        XCTAssertEqual(outbox.count, 1)
    }

    /// Same endpoint, another key: two accounts of one backend, the ordinary multi-tenant app.
    func testAReportIsNotSentWithAnotherKeyToTheSameEndpoint() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        _ = try queueUnderKeyA(sdk)

        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointA)
        waitForFlush(sdk)

        XCTAssertEqual(backend.hits, [])
        XCTAssertEqual(outbox.count, 1)
    }

    /// The key is not kept on the device, so after a relaunch the only thing that says where a
    /// queued report belongs is what was written beside it. A relaunch under another key must
    /// leave it alone; a relaunch under its own key delivers it.
    func testTheBindingSurvivesARelaunch() throws {
        let directory = tempDirectory()
        let first = makeSDK(outbox: FeedbackOutbox(directory: directory))
        let reportId = try queueUnderKeyA(first)

        let asTenantB = makeSDK(outbox: FeedbackOutbox(directory: directory)) // a new process
        asTenantB.configure(apiKey: "ck_tenant_b", endpoint: endpointB)
        waitForFlush(asTenantB)
        XCTAssertEqual(backend.hits, [])

        let outbox = FeedbackOutbox(directory: directory)
        let asTenantA = makeSDK(outbox: outbox) // and another one
        asTenantA.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        waitUntil("it is delivered") { outbox.count == 0 && !asTenantA.isFlushInProgress }
        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_a"])
        XCTAssertEqual(backend.reports.map(\.host), ["a.example.com"])
        XCTAssertTrue(try XCTUnwrap(backend.reports.first).body.contains(reportId))
    }

    /// The endpoint an app passes is compared for where it leads, not for how it is spelled.
    func testTheSameEndpointSpelledDifferentlyStillDelivers() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        _ = try queueUnderKeyA(sdk)

        sdk.configure(apiKey: "ck_tenant_a", endpoint: URL(string: "HTTPS://A.Example.com/")!)
        waitUntil("it is delivered") { outbox.count == 0 && !sdk.isFlushInProgress }

        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_a"])
    }

    /// The retries of attachments that failed are bound the same way: a report that reached
    /// tenant A but still has a screenshot to upload must not mint an upload URL with B's key.
    func testPendingAttachmentsAreNotRetriedUnderAnotherKey() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        backend.putFailure = URLError(.timedOut)
        guard case .success(.attachmentsPending) = submit(sdk, "report with a screenshot", blobs: [screenshot()]) else {
            return XCTFail("expected the screenshot to stay pending")
        }
        backend.putFailure = nil
        let before = backend.hits.count

        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointB)
        waitForFlush(sdk)

        XCTAssertEqual(backend.hits.count, before, "no mint, no upload, no re-post under tenant B's key")
        XCTAssertEqual(outbox.count, 1)
    }

    // MARK: - Reports queued by SDK 0.1.3 or older

    /// Those versions recorded no destination. The configuration of the first flush after the
    /// upgrade takes such a report (that is what the old SDK would have done with it), and from
    /// then on it is bound to that configuration like any other.
    func testAReportQueuedByAnOlderSDKBelongsToTheFirstConfigurationThatFlushes() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        var legacy = FeedbackReport(message: "QUEUED-BEFORE-THE-UPGRADE")
        legacy.reportId = "legacy"
        try outbox.enqueue(legacy, blobs: [screenshot()]) // no destination: as 0.1.3 wrote it
        let sdk = makeSDK(outbox: outbox)

        // The first flush after the upgrade runs under key A, and can't reach the server.
        backend.offline = true
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        waitForFlush(sdk)
        XCTAssertEqual(
            outbox.destination(reportId: "legacy"),
            OutboxDestination(configuration: Configuration(apiKey: "ck_tenant_a", endpoint: endpointA))
        )
        backend.offline = false

        // A later start under key B does not get it.
        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointB)
        waitForFlush(sdk)
        XCTAssertEqual(backend.hits, [])

        // Key A does.
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        waitUntil("it is delivered") { outbox.count == 0 && !sdk.isFlushInProgress }
        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_a"])
        XCTAssertTrue(try XCTUnwrap(backend.reports.first).body.contains("QUEUED-BEFORE-THE-UPGRADE"))
    }

    /// The ordinary upgrade: one key, a report waiting from before. It must not be lost.
    func testAReportQueuedByAnOlderSDKIsStillDeliveredAfterTheUpgrade() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        var legacy = FeedbackReport(message: "QUEUED-BEFORE-THE-UPGRADE")
        legacy.reportId = "legacy"
        try outbox.enqueue(legacy)
        let sdk = makeSDK(outbox: outbox)

        sdk.configure(apiKey: "ck_only_key", endpoint: endpointA)
        waitUntil("it is delivered") { outbox.count == 0 && !sdk.isFlushInProgress }

        XCTAssertEqual(backend.reports.map(\.key), ["ck_only_key"])
    }

    // MARK: - Thirty days

    func testTheAgeLimitIsThirtyDays() {
        XCTAssertEqual(CatchDev.maxQueuedAge, 30 * 24 * 60 * 60)
    }

    /// A flush that couldn't reach the server says nothing about whether its reports can be
    /// delivered: the network may be back seconds later. So it keeps its own reports, however
    /// old, instead of deleting them on the subway the day the app is opened again.
    func testAFlushThatCannotReachTheServerKeepsAReportOlderThanThirtyDays() throws {
        let clock = ManualClock()
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox, clock: clock)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        backend.offline = true
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        guard case .success(.queued(let reportId)) = submit(sdk, "written offline", blobs: [screenshot()]) else {
            return XCTFail("expected queued")
        }
        waitForFlush(sdk)

        // Day 31, opened offline: the flush can't reach the server, so the report stays.
        clock.advance(days: 31)
        sdk.flushPending()
        waitForFlush(sdk)
        XCTAssertNotNil(outbox.entry(reportId: reportId), "kept: the server was never reached")
        XCTAssertTrue(outcomes.isEmpty)
        XCTAssertTrue(warnings.lines.isEmpty, "\(warnings.lines)")

        // The network comes back, and it is delivered.
        backend.offline = false
        sdk.flushPending()
        waitForFlush(sdk)
        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_a"], "delivered, late")
        XCTAssertEqual(outbox.count, 0)
        waitUntil("onFeedbackSent reports it") { !outcomes.isEmpty }
        guard case .success = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected a delivery, got \(outcomes)")
        }
    }

    /// What the limit is for still holds offline: a report queued for a key the app no longer
    /// starts with can never be sent by this configuration, so it expires even when the flush
    /// couldn't reach the server, while the flush's own report stays.
    func testAnOfflineFlushStillExpiresAReportQueuedForAnotherKey() throws {
        let clock = ManualClock()
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox, clock: clock)
        let oldKeyReport = try queueUnderKeyA(sdk)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        backend.offline = true
        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointB)
        waitForFlush(sdk)
        let outcome = submit(sdk, "queued under key B", blobs: [screenshot()])
        guard case .success(.queued(let ownReport)) = outcome else {
            return XCTFail("expected queued, got \(outcome)")
        }
        waitForFlush(sdk)

        clock.advance(days: 31)
        sdk.flushPending() // still offline: key B's report is tried and deferred
        waitForFlush(sdk)

        XCTAssertNil(outbox.entry(reportId: oldKeyReport), "key A's report expired")
        XCTAssertNotNil(outbox.entry(reportId: ownReport), "key B's report waits for the network")
        waitUntil("onFeedbackSent reports the expired one") { !outcomes.isEmpty }
        guard case .failure(let error as CatchDevReportExpired) = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected CatchDevReportExpired, got \(outcomes)")
        }
        XCTAssertEqual(error.reportId, oldKeyReport)
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertEqual(warnings.lines.count, 1, "never silent: \(warnings.lines)")
        XCTAssertFalse(try XCTUnwrap(warnings.lines.first).contains("REPORT-FROM-TENANT-A"), "the message is not logged")
    }

    /// The limit is on waiting, not on age: a flush only runs while the app does, so a report
    /// can be older than 30 days simply because nobody opened the app. If it can be delivered
    /// when they do, it is.
    func testAReportThatCanStillBeDeliveredAfterThirtyDaysIsDeliveredNotDropped() throws {
        let clock = ManualClock()
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox, clock: clock)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        backend.offline = true
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        guard case .success(.queued) = submit(sdk, "written before a long trip", blobs: [screenshot()]) else {
            return XCTFail("expected queued")
        }
        waitForFlush(sdk)

        // Five weeks later the app is opened again, online.
        backend.offline = false
        clock.advance(days: 35)
        sdk.flushPending()
        waitForFlush(sdk)

        XCTAssertEqual(backend.reports.map(\.key), ["ck_tenant_a"], "delivered, late")
        XCTAssertEqual(outbox.count, 0)
        waitUntil("onFeedbackSent reports it") { !outcomes.isEmpty }
        guard case .success = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected a delivery, got \(outcomes)")
        }
        XCTAssertEqual(outcomes.count, 1)
        XCTAssertTrue(warnings.lines.isEmpty, "nothing was given up on: \(warnings.lines)")
    }

    /// This is what bounds a report queued for a key the app never starts with again: it
    /// expires under whichever key the SDK is running with.
    func testAReportQueuedForAnotherKeyExpiresToo() throws {
        let clock = ManualClock()
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox, clock: clock)
        let reportId = try queueUnderKeyA(sdk)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }

        sdk.configure(apiKey: "ck_tenant_b", endpoint: endpointB)
        waitForFlush(sdk)
        XCTAssertEqual(outbox.count, 1, "kept for key A")

        clock.advance(days: 31)
        sdk.flushPending()
        waitForFlush(sdk)

        XCTAssertEqual(outbox.count, 0, "but not for good")
        XCTAssertEqual(backend.hits, [])
        waitUntil("onFeedbackSent reports it") { !outcomes.isEmpty }
        guard case .failure(let error as CatchDevReportExpired) = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected CatchDevReportExpired, got \(outcomes)")
        }
        XCTAssertEqual(error.reportId, reportId)
    }

    /// When the report itself had arrived and only attachments were still waiting, they get one
    /// more try, and then the outcome says what happened: delivered, attachments not, because
    /// it expired.
    func testAnExpiredReportThatWasDeliveredReportsItsAttachmentsNotDelivered() throws {
        let clock = ManualClock()
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox, clock: clock)
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }
        sdk.configure(apiKey: "ck_tenant_a", endpoint: endpointA)
        backend.putFailure = URLError(.timedOut)
        guard case .success(.attachmentsPending) = submit(sdk, "report", blobs: [screenshot(), screenshot()]) else {
            return XCTFail("expected the attachments to stay pending")
        }
        let reportId = try XCTUnwrap(outbox.pendingReportIds().first)
        let posts = backend.reports.count

        clock.advance(days: 31)
        sdk.flushPending()
        waitForFlush(sdk)

        XCTAssertEqual(outbox.count, 0)
        XCTAssertEqual(backend.reports.count, posts + 1, "its attachments were tried once more first")
        waitUntil("onFeedbackSent reports it") { !outcomes.isEmpty }
        guard case .failure(let error as CatchDevAttachmentsNotDelivered) = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected CatchDevAttachmentsNotDelivered, got \(outcomes)")
        }
        XCTAssertEqual(error.reportId, reportId)
        XCTAssertEqual(error.missingCount, 2)
        XCTAssertEqual((error.underlyingError as? CatchDevReportExpired)?.reportId, reportId)
    }
}
