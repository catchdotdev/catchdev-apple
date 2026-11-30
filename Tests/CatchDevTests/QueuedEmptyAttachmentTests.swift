import XCTest
@testable import CatchDev

/// The server refuses an upload URL for 0 bytes, and the outbox keeps any attachment whose upload
/// fails, so a report queued with an empty attachment (0.1.5 and older let one through) asked for
/// its upload URL on every flush for a week. The delivery now drops an empty attachment before
/// asking: one warning, and the report goes without it.
final class QueuedEmptyAttachmentTests: RecordingBackendTestCase {
    private let endpoint = URL(string: "https://api.example.com")!

    /// A report as an older version queued it: a screenshot and an empty file.
    private func queueAsAnOlderVersionDid(in directory: URL) throws -> String {
        var report = FeedbackReport(message: "queued with an empty file")
        report.reportId = "queued-with-an-empty-file"
        let empty = PendingBlob(kind: .file, data: Data(), contentType: "text/plain", filename: "empty.txt", annotated: false)
        try FeedbackOutbox(directory: directory).enqueue(
            report, blobs: [screenshot(), empty],
            destination: OutboxDestination(configuration: Configuration(apiKey: "ck", endpoint: endpoint))
        )
        return report.reportId
    }

    private var uploadURLRequests: [RecordingBackend.Hit] {
        backend.hits.filter { $0.path.hasSuffix("/feedback/upload-url") }
    }

    private var emptyWarnings: [String] { warnings.lines.filter { $0.contains("empty") } }

    func testAnEmptyQueuedAttachmentIsDroppedBeforeItsUploadURLIsAskedForAndTheReportIsDelivered() throws {
        let directory = tempDirectory()
        let reportId = try queueAsAnOlderVersionDid(in: directory)
        let outbox = FeedbackOutbox(directory: directory)
        let sdk = makeSDK(outbox: outbox)
        var sent: [Result<String, Error>] = []
        sdk.onFeedbackSent = { sent.append($0) }

        sdk.configure(apiKey: "ck", endpoint: endpoint) // `start` flushes the queue
        waitForFlush(sdk)

        XCTAssertEqual(outbox.count, 0, "the report completes")
        XCTAssertEqual(uploadURLRequests.count, 1, "an upload URL for the screenshot only")
        XCTAssertFalse(uploadURLRequests.contains { $0.body.contains("\"size\":0") }, "none for 0 bytes")
        XCTAssertEqual(backend.uploads.count, 1)
        XCTAssertEqual(backend.reports.count, 1)
        XCTAssertEqual(emptyWarnings.count, 1, "said once: \(warnings.lines)")
        XCTAssertTrue(emptyWarnings.first?.contains(reportId) == true)
        waitUntil("onFeedbackSent reports the delivery") { !sent.isEmpty }
        XCTAssertEqual(try sent.first?.get(), "fb_server")
    }

    /// The report can't go out at once (offline). The empty attachment is dropped on the first
    /// try anyway, said once, and never asked about again.
    func testTheDropIsSaidOnceWhenTheReportHasToWait() throws {
        let directory = tempDirectory()
        _ = try queueAsAnOlderVersionDid(in: directory)
        let outbox = FeedbackOutbox(directory: directory)
        let sdk = makeSDK(outbox: outbox)
        backend.offline = true

        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)
        XCTAssertEqual(outbox.count, 1, "still queued: offline")
        XCTAssertEqual(emptyWarnings.count, 1)

        backend.offline = false
        sdk.flushPending()
        waitForFlush(sdk)
        XCTAssertEqual(outbox.count, 0, "delivered once back online")
        XCTAssertEqual(emptyWarnings.count, 1, "and the empty attachment is not mentioned again")
        XCTAssertEqual(uploadURLRequests.count, 1, "one upload URL, the screenshot's")
    }
}
