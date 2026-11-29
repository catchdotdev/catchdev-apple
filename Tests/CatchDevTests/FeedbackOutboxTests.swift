import XCTest
@testable import CatchDev

final class FeedbackOutboxTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("catchdev-outbox-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func report(id: String, time: String, message: String = "hi", image: Data? = nil) -> FeedbackReport {
        var report = FeedbackReport(message: message)
        report.reportId = id
        report.time = time
        report.imageData = image
        return report
    }

    private func blob(_ bytes: Int, kind: AttachmentKind = .screenshot) -> PendingBlob {
        PendingBlob(
            kind: kind, data: Data(repeating: 0xAB, count: bytes),
            contentType: "image/jpeg", filename: "a.jpg", annotated: false
        )
    }

    private let uploadedRef = Attachment(
        key: "feedback/uploads/x.jpg", kind: .screenshot,
        contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
    )

    // MARK: - Report round-trip

    func testEnqueueThenPendingRoundTripsTheReport() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1", message: "hello"))
        let pending = outbox.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.report.reportId, "a")
        XCTAssertEqual(pending.first?.report.message, "hello")
    }

    func testScreenshotIsPersistedAndRestored() throws {
        let outbox = FeedbackOutbox(directory: dir)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0x01, 0x02])
        try outbox.enqueue(report(id: "a", time: "t1", image: jpeg))
        XCTAssertEqual(outbox.pending().first?.report.imageData, jpeg)
    }

    func testReportWithoutScreenshotRoundTripsWithNilImage() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1", image: nil))
        XCTAssertNil(outbox.pending().first?.report.imageData)
    }

    func testPendingIsOrderedOldestFirstByReportTime() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "c", time: "2026-01-03"))
        try outbox.enqueue(report(id: "a", time: "2026-01-01"))
        try outbox.enqueue(report(id: "b", time: "2026-01-02"))
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["a", "b", "c"])
    }

    func testRemoveDeletesOnlyTheNamedEntry() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"))
        try outbox.enqueue(report(id: "b", time: "t2"))
        outbox.remove(reportId: "a")
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["b"])
        XCTAssertEqual(outbox.count, 1)
    }

    /// iOS encrypts an app's files while the device is locked, and an app can run then (a
    /// location update, a push). A `report.json` that is there but can't be read is a queued
    /// report waiting for the unlock, not the residue of a crash: the outbox used to delete it,
    /// and with it every report the user had waiting.
    func testAnEntryThatCannotBeReadRightNowIsKeptAndComesBack() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "locked", time: "t1", message: "written before the lock"), blobs: [blob(16)])
        let file = dir.appendingPathComponent("locked/report.json")
        let readable = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]
        // What a locked device looks like from here: the file is listed, reading it fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        try XCTSkipIf((try? Data(contentsOf: file)) != nil, "running as a user that file permissions don't stop")

        XCTAssertEqual(outbox.pendingReportIds(), [], "not deliverable while it can't be read")
        XCTAssertEqual(outbox.removeExpired(now: Date(), maxAge: 0), [], "and not expired unread either")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "but still there")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("locked/blobs/0.bin").path),
            "with its attachment"
        )

        // Unlocked: it is the same queued report as before.
        try FileManager.default.setAttributes([.posixPermissions: readable ?? 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(outbox.pendingReportIds(), ["locked"])
        XCTAssertEqual(outbox.entry(reportId: "locked")?.report.message, "written before the lock")
    }

    func testCorruptEntryIsSkipped() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"))
        let bogus = dir.appendingPathComponent("bogus", isDirectory: true)
        try FileManager.default.createDirectory(at: bogus, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: bogus.appendingPathComponent("report.json"))
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["a"])
    }

    func testCountReflectsEnqueuedReports() throws {
        let outbox = FeedbackOutbox(directory: dir)
        XCTAssertEqual(outbox.count, 0)
        try outbox.enqueue(report(id: "a", time: "t1"))
        XCTAssertEqual(outbox.count, 1)
    }

    // MARK: - Pending attachment blobs

    func testEnqueuePersistsPendingBlobBytesAndMetadata() throws {
        let outbox = FeedbackOutbox(directory: dir)
        let recording = PendingBlob(
            kind: .recording, data: Data(repeating: 0x07, count: 128),
            contentType: "video/mp4", filename: "clip.mp4", annotated: false
        )
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(64), recording])

        let entry = try XCTUnwrap(outbox.pending().first)
        XCTAssertEqual(entry.blobs.map(\.index), [0, 1], "blob indices are stable and ordered")
        XCTAssertEqual(entry.blobs[0].kind, .screenshot)
        XCTAssertEqual(entry.blobs[0].size, 64)
        XCTAssertEqual(entry.blobs[1].kind, .recording)
        XCTAssertEqual(entry.blobs[1].contentType, "video/mp4")
        XCTAssertEqual(entry.blobs[1].filename, "clip.mp4")
        XCTAssertTrue(entry.report.attachments.isEmpty, "nothing is uploaded yet")

        XCTAssertEqual(outbox.blobData(reportId: "a", index: 0)?.count, 64)
        XCTAssertEqual(outbox.blobData(reportId: "a", index: 1), recording.data)
    }

    func testMarkUploadedAppendsAttachmentRefAndDeletesTheBlob() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(64), blob(32)])

        let attachment = Attachment(
            key: "feedback/uploads/x.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 64, filename: "a.jpg", annotated: nil
        )
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: attachment)

        let entry = try XCTUnwrap(outbox.pending().first)
        XCTAssertEqual(entry.report.attachments, [attachment], "the ref is persisted into report.json")
        XCTAssertEqual(entry.blobs.map(\.index), [1], "the uploaded blob's bytes are dropped")
        XCTAssertNil(outbox.blobData(reportId: "a", index: 0))
        XCTAssertEqual(outbox.blobData(reportId: "a", index: 1)?.count, 32)
    }

    /// A1. Recording an upload is ONE atomic write (the blob's receipt) followed by dropping
    /// the bytes. If that write fails — disk full, unwritable volume — nothing may be dropped:
    /// the bytes are the only copy of the user's evidence. The old code wrote the reference
    /// with `try?` and deleted the bytes regardless, losing BOTH.
    func testMarkUploadedKeepsTheBlobBytesWhenTheReceiptCannotBeWritten() throws {
        let disk = ScriptedWriter()
        let outbox = FeedbackOutbox(directory: dir, writeFile: disk.write)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])

        disk.failEveryWrite = true // the disk fills up mid-delivery
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef)

        XCTAssertEqual(
            outbox.blobData(reportId: "a", index: 0)?.count, 16,
            "a failed write must NOT drop the bytes — they are the only copy of the evidence"
        )
        let entry = try XCTUnwrap(outbox.entry(reportId: "a"))
        XCTAssertTrue(entry.report.attachments.isEmpty, "and no reference was persisted either")
        XCTAssertEqual(entry.blobs.map(\.index), [0], "the blob is still pending, so the retry re-uploads it")
        XCTAssertNil(outbox.uploadedAttachment(reportId: "a", index: 0))

        // Space frees up: the retry records the upload for real.
        disk.failEveryWrite = false
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef)
        XCTAssertEqual(outbox.entry(reportId: "a")?.report.attachments, [uploadedRef])
        XCTAssertNil(outbox.blobData(reportId: "a", index: 0), "now the bytes may go")
    }

    /// A2. A throw part-way through `enqueue` left the blob bytes it had already written inside
    /// a folder with no `report.json` — invisible to `pending()`, counted by no cap, reaped by
    /// nothing. Pure disk leak.
    func testEnqueueLeavesNothingBehindWhenItThrowsPartWay() throws {
        let disk = ScriptedWriter()
        // The blobs land; the report.json write is what fails.
        disk.failWrite = { $0.lastPathComponent == "report.json" }
        let outbox = FeedbackOutbox(directory: dir, writeFile: disk.write)

        XCTAssertThrowsError(try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(4096)]))

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("a").path),
            "a half-written entry must not orphan its blob bytes on disk"
        )
        XCTAssertEqual(outbox.count, 0)
        XCTAssertEqual(outbox.totalBytes, 0, "no cap would ever account for an orphaned entry")
    }

    func testUploadedAttachmentIsTheReceiptThatProvesABlobReachedR2() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16), blob(32)])
        let attachment = Attachment(
            key: "feedback/uploads/x.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
        )
        XCTAssertNil(outbox.uploadedAttachment(reportId: "a", index: 0), "nothing is uploaded yet")

        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: attachment)

        XCTAssertEqual(outbox.uploadedAttachment(reportId: "a", index: 0), attachment)
        XCTAssertNil(outbox.uploadedAttachment(reportId: "a", index: 1), "the other blob is still pending")
        XCTAssertNil(outbox.uploadedAttachment(reportId: "nope", index: 0))
    }

    func testMarkUploadedIsIdempotent() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])
        let attachment = Attachment(
            key: "feedback/uploads/x.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
        )
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: attachment)
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: attachment)
        XCTAssertEqual(outbox.pending().first?.report.attachments.count, 1)
    }

    /// Idempotency must key on the BLOB, not on the `Attachment` value: a second upload of the
    /// same bytes gets a different R2 key, so the two references are never equal. Recording
    /// both would list the same screenshot twice in the delivered report.
    func testMarkUploadedIgnoresASecondUploadOfTheSameBlobEvenWithADifferentKey() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])
        let first = Attachment(
            key: "feedback/uploads/1.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
        )
        let second = Attachment(
            key: "feedback/uploads/2.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
        )
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: first)
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: second)

        XCTAssertEqual(
            outbox.pending().first?.report.attachments, [first],
            "the same evidence must never be listed twice"
        )
    }

    func testEntryReadsOneEntryFreshFromDisk() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])
        let attachment = Attachment(
            key: "feedback/uploads/x.jpg", kind: .screenshot,
            contentType: "image/jpeg", size: 16, filename: "a.jpg", annotated: nil
        )

        let stale = try XCTUnwrap(outbox.entry(reportId: "a"))
        XCTAssertEqual(stale.blobs.count, 1)
        XCTAssertTrue(stale.report.attachments.isEmpty)

        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: attachment)

        let fresh = try XCTUnwrap(outbox.entry(reportId: "a"))
        XCTAssertEqual(fresh.report.attachments, [attachment], "a re-read sees the persisted ref")
        XCTAssertTrue(fresh.blobs.isEmpty, "a re-read sees the uploaded blob's bytes are gone")
        XCTAssertNil(outbox.entry(reportId: "nope"))
    }

    // MARK: - Attachment attempts (the give-up limit's counter)

    /// The counter that bounds the attachment retry lives on disk, next to its entry, so a
    /// relaunch can neither reset it nor lose it.
    func testAttachmentAttemptsArePersistedPerEntryAndSurviveARelaunch() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])
        try outbox.enqueue(report(id: "b", time: "t2"))
        XCTAssertEqual(outbox.attachmentAttempts(reportId: "a"), 0)

        XCTAssertEqual(outbox.recordAttachmentAttempt(reportId: "a"), 1)
        XCTAssertEqual(outbox.recordAttachmentAttempt(reportId: "a"), 2)

        let relaunched = FeedbackOutbox(directory: dir) // a new process reading the same disk
        XCTAssertEqual(relaunched.attachmentAttempts(reportId: "a"), 2)
        XCTAssertEqual(relaunched.attachmentAttempts(reportId: "b"), 0, "counted per entry")
        XCTAssertEqual(relaunched.entry(reportId: "a")?.blobs.count, 1, "the bytes are untouched")
    }

    func testAttachmentAttemptsGoWithTheirEntry() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"))
        outbox.recordAttachmentAttempt(reportId: "a")
        outbox.remove(reportId: "a")
        XCTAssertEqual(outbox.attachmentAttempts(reportId: "a"), 0)

        // Counting an attempt for an entry that is gone must not resurrect its folder.
        outbox.recordAttachmentAttempt(reportId: "a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a").path))
        XCTAssertEqual(outbox.count, 0)
    }

    /// The backoff waits from the last counted attempt: the time it was counted at, kept as the
    /// attempts file's modification date. No new file, and a relaunch reads the same time.
    func testLastAttachmentAttemptIsTheTimeTheAttemptWasCountedAt() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)])
        XCTAssertNil(outbox.lastAttachmentAttempt(reportId: "a"), "no attempt counted yet")

        let first = Date(timeIntervalSinceReferenceDate: 800_000_000)
        outbox.recordAttachmentAttempt(reportId: "a", at: first)
        XCTAssertEqual(try XCTUnwrap(outbox.lastAttachmentAttempt(reportId: "a")).timeIntervalSince(first), 0, accuracy: 0.001)

        let second = first.addingTimeInterval(90)
        outbox.recordAttachmentAttempt(reportId: "a", at: second)
        let relaunched = FeedbackOutbox(directory: dir)
        XCTAssertEqual(try XCTUnwrap(relaunched.lastAttachmentAttempt(reportId: "a")).timeIntervalSince(second), 0, accuracy: 0.001)
        XCTAssertEqual(relaunched.attachmentAttempts(reportId: "a"), 2)
        XCTAssertNil(relaunched.lastAttachmentAttempt(reportId: "gone"))
    }

    // MARK: - Attachment limit

    /// An entry queued before the limit existed can hold more than the server keeps. Trimming
    /// it deletes the extras on disk, screenshots first and then the lowest indices, counting
    /// the references the report already lists.
    func testTrimAttachmentsDeletesTheBlobsPastTheLimitScreenshotsFirst() throws {
        let outbox = FeedbackOutbox(directory: dir)
        let files = (0..<11).map { _ in blob(16, kind: .file) }
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: files + [blob(16, kind: .screenshot)])
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef) // uploads count too

        XCTAssertEqual(outbox.trimAttachments(reportId: "a").map(\.index), [9, 10])
        let entry = try XCTUnwrap(outbox.entry(reportId: "a"))
        XCTAssertEqual(entry.report.attachments.count, 1, "the uploaded one is kept")
        XCTAssertEqual(entry.blobs.map(\.index), Array(1...8) + [11], "with eight files and the screenshot")
        XCTAssertNil(outbox.blobData(reportId: "a", index: 9), "the dropped bytes are gone from disk")
        XCTAssertEqual(outbox.trimAttachments(reportId: "a"), [], "a trimmed entry has nothing more to drop")
    }

    func testTrimAttachmentsLeavesAnEntryWithinTheLimitAlone() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: (0..<10).map { _ in blob(16, kind: .file) })
        XCTAssertEqual(outbox.trimAttachments(reportId: "a"), [])
        XCTAssertEqual(outbox.entry(reportId: "a")?.blobs.count, 10)
        XCTAssertEqual(outbox.trimAttachments(reportId: "gone"), [])
    }

    func testRemoveDeletesPendingBlobsToo() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(64)])
        outbox.remove(reportId: "a")
        XCTAssertEqual(outbox.count, 0)
        XCTAssertNil(outbox.blobData(reportId: "a", index: 0))
        XCTAssertEqual(outbox.totalBytes, 0)
    }

    // MARK: - Caps
    //
    // The unified rule, shared VERBATIM with the Android outbox (`enforceCapacity` in its
    // `FeedbackOutbox.kt`) — the same input must evict the same entries on both platforms:
    //
    //     evict oldest-first while  count > maxEntries
    //                          OR  (totalBytes > maxBytes AND more than one entry remains)
    //
    // `totalBytes` is what the entries occupy on disk (report.json + descriptors + pending
    // attachment bytes), measured the same way as Android's `bytesOf()`. The blobs below are
    // large relative to that per-entry metadata (a few hundred bytes) so the budgets read clearly.

    func testEnqueueBeyondMaxEntriesDropsOldest() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 2)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"))
        try outbox.enqueue(report(id: "b", time: "2026-01-02"))
        try outbox.enqueue(report(id: "c", time: "2026-01-03"))
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["b", "c"])
    }

    func testEnqueueBeyondByteBudgetDropsOldestFirst() throws {
        // Budget fits two 4 KB entries, not three.
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 50, maxBytes: 10_000)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(4096)])
        try outbox.enqueue(report(id: "b", time: "2026-01-02"), blobs: [blob(4096)])
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["a", "b"])
        XCTAssertLessThanOrEqual(outbox.totalBytes, 10_000)

        try outbox.enqueue(report(id: "c", time: "2026-01-03"), blobs: [blob(4096)])
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["b", "c"],
                       "the byte budget must evict the OLDEST entry, not the newest")
        XCTAssertLessThanOrEqual(outbox.totalBytes, 10_000, "and it must actually get under budget")
    }

    /// An entry bigger than the whole budget is never DROPPED — and it does not get to destroy
    /// the reports already queued beside it either. Evicting them could not bring the outbox
    /// under budget (the oversized entry alone is already over it), so it would trade N good
    /// reports for nothing.
    ///
    /// Mirrors Android's `anOversizedNewEntryDoesNotCannibaliseTheReportsAlreadyQueued`. These
    /// two SDKs have drifted apart on this rule twice; keep the assertions identical.
    func testAnOversizedNewEntryDoesNotCannibaliseTheReportsAlreadyQueued() throws {
        let outbox = FeedbackOutbox(directory: dir, maxBytes: 10_000)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(2048)])
        try outbox.enqueue(report(id: "b", time: "2026-01-02"), blobs: [blob(2048)])
        try outbox.enqueue(report(id: "big", time: "2026-01-03"), blobs: [blob(40_000)])

        XCTAssertEqual(
            outbox.pending().map(\.report.reportId), ["a", "b", "big"],
            "evicting a and b could not get us under the budget — so they are kept"
        )
        XCTAssertEqual(
            outbox.blobData(reportId: "big", index: 0)?.count, 40_000,
            "and the oversized entry keeps the evidence that made it oversized"
        )
    }

    /// The lone-entry clause, on its own: one report whose recording alone blows the budget is
    /// kept rather than destroyed.
    func testALoneOversizedEntryIsNeverEvicted() throws {
        let outbox = FeedbackOutbox(directory: dir, maxBytes: 1_000)
        try outbox.enqueue(report(id: "big", time: "2026-01-01"), blobs: [blob(40_000)])

        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["big"])
        XCTAssertEqual(outbox.blobData(reportId: "big", index: 0)?.count, 40_000)
    }

    /// Same floor rule when the oversized entry is the one a worker is mid-delivery on.
    /// Mirrors Android's `anOversizedEntryBeingDeliveredDoesNotCannibaliseTheReportsAlreadyQueued`.
    func testAnOversizedEntryBeingDeliveredDoesNotCannibaliseTheReportsAlreadyQueued() throws {
        let outbox = FeedbackOutbox(directory: dir, maxBytes: 10_000)
        try outbox.enqueue(report(id: "big", time: "2026-01-01"), blobs: [blob(40_000)])
        XCTAssertTrue(outbox.hold("big"), "a worker is uploading its blob right now")
        try outbox.enqueue(report(id: "queued", time: "2026-01-02"), blobs: [blob(2048)])

        XCTAssertEqual(
            outbox.blobData(reportId: "big", index: 0)?.count, 40_000,
            "the held entry is never evicted"
        )
        XCTAssertEqual(
            outbox.pendingReportIds(), ["queued"],
            "...and it does not get to destroy its neighbour either (the held one stays hidden)"
        )
        outbox.release("big")
    }

    /// The COUNT cap keeps working even when an oversized entry has switched the byte cap off —
    /// the floor rule suspends the byte budget, not the whole capacity sweep. This is what bounds
    /// disk growth while an oversized entry is queued.
    /// Mirrors Android's `theCountCapStillEvictsWhenAnOversizedEntryDisablesTheByteCap`.
    func testCountCapStillEvictsWhenAnOversizedEntryDisablesTheByteCap() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 2, maxBytes: 100)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(50)])
        try outbox.enqueue(report(id: "b", time: "2026-01-02"), blobs: [blob(50)])
        try outbox.enqueue(report(id: "big", time: "2026-01-03"), blobs: [blob(500)])

        XCTAssertEqual(
            outbox.pending().map(\.report.reportId), ["b", "big"],
            "the count cap evicts the oldest; the byte cap stands down"
        )
    }

    // MARK: - The delivery claim (hold / release)

    /// B1. The claim lives in the outbox precisely so the CAPS can see it: an entry that a
    /// delivery is uploading right now must never be evicted. Deleting its folder underneath
    /// the deliverer strands the blob it is mid-upload, and the deliverer — finding the bytes
    /// gone — would POST the report with an empty `attachments` array and let the 2xx ack make
    /// the loss permanent.
    func testAnEntryBeingDeliveredIsNeverEvictedByTheCaps() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 1, maxBytes: 100)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(50)])
        XCTAssertTrue(outbox.hold("a"), "a delivery claims the entry and starts uploading its blob")

        // Both caps want the oldest entry ("a") gone — it is over the count cap AND the queue is
        // over the byte budget. It is being delivered, so it stays.
        try outbox.enqueue(report(id: "b", time: "2026-01-02"), blobs: [blob(90)])

        XCTAssertEqual(outbox.count, 2, "a held entry is never the eviction victim")
        XCTAssertEqual(
            outbox.blobData(reportId: "a", index: 0)?.count, 50,
            "the bytes the deliverer is uploading are still there"
        )
        XCTAssertNotNil(outbox.entry(reportId: "a"))
        XCTAssertEqual(
            outbox.pending().map(\.report.reportId), ["b"],
            "a held entry is hidden from every other deliverer"
        )
        XCTAssertEqual(outbox.pendingReportIds(), ["b"])

        // Released (delivery finished/failed): it is visible — and evictable — again.
        outbox.release("a")
        XCTAssertEqual(outbox.pendingReportIds(), ["a", "b"])
        try outbox.enqueue(report(id: "c", time: "2026-01-03"))
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["c"], "maxEntries = 1")
    }

    /// The caps tell the caller what they evicted, so every report gets its final outcome:
    /// whether its report had reached the server, and if so, how many of its attachments never
    /// uploaded (no receipt, bytes still on disk).
    func testEnqueueReturnsTheEntriesTheCapsEvicted() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 2)
        XCTAssertEqual(try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(16), blob(16), blob(16)]), [])
        XCTAssertEqual(try outbox.enqueue(report(id: "b", time: "2026-01-02"), blobs: [blob(16)]), [])
        // "a" reached the server once; one of its three attachments uploaded.
        outbox.recordAttachmentAttempt(reportId: "a")
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef)

        XCTAssertEqual(
            try outbox.enqueue(report(id: "c", time: "2026-01-03")),
            [OutboxEviction(reportId: "a", reportDelivered: true, missingAttachments: 2)]
        )
        XCTAssertEqual(
            try outbox.enqueue(report(id: "d", time: "2026-01-04")),
            [OutboxEviction(reportId: "b", reportDelivered: false, missingAttachments: 0)]
        )
        XCTAssertEqual(outbox.pendingReportIds(), ["c", "d"])
    }

    /// A delivered entry whose every blob uploaded is still queued only because the server
    /// stored fewer references than were listed, a count the outbox doesn't keep. It reports
    /// at least one missing attachment, never zero.
    func testAnEvictedDeliveredEntryWithEveryBlobUploadedStillMissesOne() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 1)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(16)])
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef)
        outbox.recordAttachmentAttempt(reportId: "a")

        XCTAssertEqual(
            try outbox.enqueue(report(id: "b", time: "2026-01-02")),
            [OutboxEviction(reportId: "a", reportDelivered: true, missingAttachments: 1)]
        )
    }

    func testHoldIsExclusiveAndReleaseGivesItBack() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"))
        XCTAssertTrue(outbox.hold("a"))
        XCTAssertFalse(outbox.hold("a"), "a second deliverer must not get the same entry")
        outbox.release("a")
        XCTAssertTrue(outbox.hold("a"))
    }

    func testPendingReportIdsMatchesPendingWithoutLoadingAnyBytes() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "b", time: "2026-01-02", image: Data([0xFF, 0xD8])), blobs: [blob(16)])
        try outbox.enqueue(report(id: "a", time: "2026-01-01"))
        XCTAssertEqual(outbox.pendingReportIds(), ["a", "b"])
        XCTAssertEqual(outbox.pendingReportIds(), outbox.pending().map(\.report.reportId))
    }

    func testByteBudgetCountsUploadedBlobsAsFreed() throws {
        let outbox = FeedbackOutbox(directory: dir, maxBytes: 10_000)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"), blobs: [blob(4096)])
        let queued = outbox.totalBytes
        XCTAssertGreaterThan(queued, 4096, "the bytes awaiting upload are on the books")

        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: Attachment(
            key: "k", kind: .screenshot, contentType: "image/jpeg",
            size: 4096, filename: nil, annotated: nil
        ))

        XCTAssertLessThan(
            outbox.totalBytes, 1_000,
            """
            uploaded bytes no longer count against the budget — they are gone from disk, and all \
            that is left on the books is the entry's metadata (report.json + the descriptor \
            carrying the receipt)
            """
        )
    }

    /// `enqueue` writes the attachment bytes with the lock RELEASED — they run to tens of
    /// megabytes, and that same lock is taken by the reporter's thread and by the delivery
    /// pipeline, so holding it across the write would stall them for the length of the disk IO.
    ///
    /// What makes that safe is the `writing` set. The folder being filled has no `report.json`
    /// yet, so anything sweeping the queue in that window (a concurrent enqueue's cap check, a
    /// flush building its work list) would otherwise take it for the residue of a crashed enqueue
    /// and REAP it — deleting the user's bytes out from under the write in progress.
    func testAnEntryStillBeingWrittenIsNeitherVisibleNorReapedByAConcurrentSweep() throws {
        let disk = ScriptedWriter()
        let outbox = FeedbackOutbox(directory: dir, writeFile: disk.write)
        try outbox.enqueue(report(id: "old", time: "2026-01-01"))

        // Sweep the queue from another thread while the new entry's blob bytes are going down.
        var swept: [String] = []
        disk.onWrite = { [unowned outbox] url in
            guard url.lastPathComponent == "0.bin" else { return }
            let done = self.expectation(description: "concurrent sweep")
            DispatchQueue.global().async {
                swept = outbox.pendingReportIds() // this is what reaps half-written folders
                done.fulfill()
            }
            // A lock held across the blob write would park the sweep here until the timeout.
            self.wait(for: [done], timeout: 5)
        }
        try outbox.enqueue(report(id: "new", time: "2026-01-02"), blobs: [blob(2048)])

        XCTAssertEqual(swept, ["old"], "an entry still being written is not on the queue yet")
        XCTAssertEqual(
            outbox.pendingReportIds(), ["old", "new"],
            "and it joins the queue, intact, the moment its report.json lands"
        )
        XCTAssertEqual(
            outbox.blobData(reportId: "new", index: 0)?.count, 2048,
            "the sweep must not reap the folder whose bytes are still being written"
        )
    }

    // MARK: - Destination (which key and endpoint an entry was queued for)

    private func destination(key: String, endpoint: String = "https://api.example.com") -> OutboxDestination {
        OutboxDestination(configuration: Configuration(apiKey: key, endpoint: URL(string: endpoint)!))
    }

    func testAnEntryRecordsWhereItIsGoingAndARelaunchReadsItBack() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)], destination: destination(key: "ck_a"))

        let relaunched = FeedbackOutbox(directory: dir) // a new process reading the same disk
        XCTAssertEqual(relaunched.destination(reportId: "a"), destination(key: "ck_a"))
        XCTAssertNotEqual(relaunched.destination(reportId: "a"), destination(key: "ck_b"), "another key")
        XCTAssertNotEqual(
            relaunched.destination(reportId: "a"),
            destination(key: "ck_a", endpoint: "https://eu.example.com"), "another endpoint"
        )
        XCTAssertNil(relaunched.destination(reportId: "gone"))
    }

    /// "The access key is never stored on the device" has to stay true: what identifies the key
    /// on disk is its SHA-256, and nothing in the entry's folder contains the key itself.
    func testTheAccessKeyItselfIsNeverWrittenToDisk() throws {
        let key = "ck_live_0123456789abcdef"
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(
            report(id: "a", time: "t1", image: Data([0xFF, 0xD8])), blobs: [blob(16)],
            destination: destination(key: key)
        )
        outbox.recordAttachmentAttempt(reportId: "a")

        XCTAssertEqual(
            destination(key: "abc").keyHash,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256, in hex"
        )
        let files = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where !file.hasDirectoryPath {
            let bytes = try Data(contentsOf: file)
            XCTAssertNil(bytes.range(of: Data(key.utf8)), "\(file.lastPathComponent) contains the access key")
            checked += 1
        }
        XCTAssertGreaterThanOrEqual(checked, 5, "report, destination, blob, descriptor, screenshot, attempts")
    }

    /// The spelling of an endpoint doesn't change where a request goes. An app that tidies its
    /// endpoint between two releases must not strand the reports queued under the old spelling.
    func testADestinationIgnoresTheSpellingOfTheEndpoint() {
        let canonical = destination(key: "k", endpoint: "https://api.example.com")
        for spelling in ["https://api.example.com/", "HTTPS://API.Example.COM", "https://api.example.com//"] {
            XCTAssertEqual(destination(key: "k", endpoint: spelling), canonical, spelling)
        }
        XCTAssertEqual(
            destination(key: "k", endpoint: "http://127.0.0.1:4000/").endpoint, "http://127.0.0.1:4000"
        )
        XCTAssertEqual(destination(key: "k", endpoint: "http://[::1]:4000/").endpoint, "http://[::1]:4000")
        XCTAssertEqual(
            destination(key: "k", endpoint: "https://example.com/Base/").endpoint, "https://example.com/Base",
            "a path keeps its case"
        )
        for different in ["https://api.example.com:8443", "https://api.example.org", "https://api.example.com/v2"] {
            XCTAssertNotEqual(destination(key: "k", endpoint: different), canonical, different)
        }
    }

    /// An entry queued by SDK 0.1.3 or older has no `destination.json`. The first flush after
    /// the upgrade gives it the configuration it runs under, once; after that it is bound like
    /// any other entry, and a later configuration can't take it over.
    func testEntriesWithoutADestinationAreAdoptedOnce() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "legacy", time: "2026-01-01")) // no destination: as 0.1.3 wrote it
        try outbox.enqueue(report(id: "bound", time: "2026-01-02"), destination: destination(key: "ck_other"))
        XCTAssertNil(outbox.destination(reportId: "legacy"), "precondition")

        XCTAssertEqual(outbox.adoptEntriesWithoutDestination(destination(key: "ck_first")), 1)
        XCTAssertEqual(outbox.destination(reportId: "legacy"), destination(key: "ck_first"))
        XCTAssertEqual(outbox.destination(reportId: "bound"), destination(key: "ck_other"), "untouched")

        XCTAssertEqual(outbox.adoptEntriesWithoutDestination(destination(key: "ck_second")), 0)
        XCTAssertEqual(
            FeedbackOutbox(directory: dir).destination(reportId: "legacy"), destination(key: "ck_first"),
            "adopted once, for good"
        )
    }

    /// A `destination.json` that is there but unreadable must not be mistaken for "queued by an
    /// old SDK" and handed to whoever flushes next: it matches nothing.
    func testAnUnreadableDestinationIsNotAdopted() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), destination: destination(key: "ck_a"))
        try Data("not json".utf8).write(to: dir.appendingPathComponent("a/destination.json"))

        XCTAssertEqual(outbox.adoptEntriesWithoutDestination(destination(key: "ck_b")), 0)
        XCTAssertNil(outbox.destination(reportId: "a"))
    }

    /// The destination is on disk before `report.json` makes the entry visible, so a flush
    /// never meets an entry of this SDK version without one (and adopts it for the wrong key).
    func testTheDestinationIsWrittenBeforeTheEntryBecomesVisible() throws {
        let disk = ScriptedWriter()
        var written: [String] = []
        disk.onWrite = { written.append($0.lastPathComponent) }
        let outbox = FeedbackOutbox(directory: dir, writeFile: disk.write)

        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(16)], destination: destination(key: "ck_a"))

        let destinationIndex = try XCTUnwrap(written.firstIndex(of: "destination.json"))
        let reportIndex = try XCTUnwrap(written.firstIndex(of: "report.json"))
        XCTAssertLessThan(destinationIndex, reportIndex)
        XCTAssertEqual(written.last, "report.json", "report.json is what publishes the entry")
    }

    // MARK: - Age limit

    private func time(_ secondsAgo: TimeInterval, from now: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(-secondsAgo))
    }

    func testRemoveExpiredDeletesOnlyTheEntriesOlderThanTheLimit() throws {
        let now = Date()
        let day: TimeInterval = 24 * 60 * 60
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "old", time: time(31 * day, from: now)), blobs: [blob(16)])
        try outbox.enqueue(report(id: "older", time: time(90 * day, from: now)))
        try outbox.enqueue(report(id: "recent", time: time(29 * day, from: now)), blobs: [blob(16)])
        try outbox.enqueue(report(id: "new", time: time(0, from: now)))
        try outbox.enqueue(report(id: "ahead", time: time(-2 * day, from: now))) // a clock that was set forward

        let expired = outbox.removeExpired(now: now, maxAge: 30 * day)

        XCTAssertEqual(expired.map(\.reportId), ["older", "old"], "oldest first")
        XCTAssertEqual(outbox.pendingReportIds(), ["recent", "new", "ahead"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("old").path))
        XCTAssertNil(outbox.blobData(reportId: "old", index: 0), "its attachment bytes are gone too")
        XCTAssertEqual(outbox.removeExpired(now: now, maxAge: 30 * day), [], "nothing more to drop")
    }

    /// Like an eviction, an expiry says what was lost: the whole report, or (when the report
    /// had already reached the server) the attachments still waiting.
    func testRemoveExpiredSaysWhatWasLost() throws {
        let now = Date()
        let day: TimeInterval = 24 * 60 * 60
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "delivered", time: time(50 * day, from: now)), blobs: [blob(16), blob(16), blob(16)])
        outbox.recordAttachmentAttempt(reportId: "delivered") // its report POST got a 2xx
        outbox.markUploaded(reportId: "delivered", blobIndex: 0, attachment: uploadedRef)
        try outbox.enqueue(report(id: "undelivered", time: time(40 * day, from: now)), blobs: [blob(16)])

        XCTAssertEqual(outbox.removeExpired(now: now, maxAge: 30 * day), [
            OutboxEviction(reportId: "delivered", reportDelivered: true, missingAttachments: 2),
            OutboxEviction(reportId: "undelivered", reportDelivered: false, missingAttachments: 0),
        ])
    }

    /// Nothing may outstay the limit, so a `time` that can't be read counts as too old. No SDK
    /// version writes one; this is a damaged entry.
    func testAnEntryWhoseTimeCannotBeReadCountsAsExpired() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "not a time"))
        XCTAssertEqual(outbox.removeExpired(now: Date(), maxAge: 30 * 24 * 60 * 60).map(\.reportId), ["a"])
        XCTAssertEqual(outbox.count, 0)
    }

    /// A delivery is uploading it right now: deleting its folder underneath would strand the
    /// upload. It is dropped by the next sweep instead.
    func testAnEntryBeingDeliveredIsNotExpiredUnderItsDelivery() throws {
        let now = Date()
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: time(40 * 24 * 60 * 60, from: now)), blobs: [blob(16)])
        XCTAssertTrue(outbox.hold("a"))

        XCTAssertEqual(outbox.removeExpired(now: now, maxAge: 30 * 24 * 60 * 60), [])
        XCTAssertEqual(outbox.blobData(reportId: "a", index: 0)?.count, 16)

        outbox.release("a")
        XCTAssertEqual(outbox.removeExpired(now: now, maxAge: 30 * 24 * 60 * 60).map(\.reportId), ["a"])
    }

    // MARK: - Purge (CatchDev.reset)

    func testRemoveAllEmptiesTheOutboxWhateverStateTheEntriesAreIn() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "queued", time: "2026-01-01"), blobs: [blob(64)], destination: destination(key: "a"))
        try outbox.enqueue(report(id: "other-key", time: "2026-01-02"), destination: destination(key: "b"))
        try outbox.enqueue(report(id: "held", time: "2026-01-03"), blobs: [blob(64)])
        try outbox.enqueue(report(id: "half-sent", time: "2026-01-04"), blobs: [blob(64)])
        outbox.recordAttachmentAttempt(reportId: "half-sent")
        XCTAssertTrue(outbox.hold("held"), "a delivery is uploading it")
        XCTAssertTrue(outbox.contains(reportId: "held"))

        XCTAssertEqual(outbox.removeAll(), 4)

        XCTAssertEqual(outbox.count, 0)
        XCTAssertEqual(outbox.totalBytes, 0)
        XCTAssertFalse(outbox.contains(reportId: "held"), "the deliverer holding it can see it is gone")
        XCTAssertNil(outbox.blobData(reportId: "held", index: 0))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "nothing left on disk")
        XCTAssertEqual(outbox.removeAll(), 0)
        XCTAssertEqual(FeedbackOutbox(directory: dir.appendingPathComponent("never-created")).removeAll(), 0)
    }

    /// An entry whose folder is being written while the purge runs belongs to a submission made
    /// as the purge was: it is neither half-deleted nor lost.
    func testRemoveAllLeavesAnEntryThatIsBeingWrittenAtThatMoment() throws {
        let disk = ScriptedWriter()
        let outbox = FeedbackOutbox(directory: dir, writeFile: disk.write)
        try outbox.enqueue(report(id: "old", time: "2026-01-01"))

        var removed = -1
        disk.onWrite = { [unowned outbox] url in
            guard url.lastPathComponent == "0.bin" else { return }
            let done = self.expectation(description: "concurrent purge")
            DispatchQueue.global().async {
                removed = outbox.removeAll()
                done.fulfill()
            }
            self.wait(for: [done], timeout: 5)
        }
        try outbox.enqueue(report(id: "new", time: "2026-01-02"), blobs: [blob(2048)])

        XCTAssertEqual(removed, 1, "the entry that was queued is purged")
        XCTAssertEqual(outbox.pendingReportIds(), ["new"])
        XCTAssertEqual(outbox.blobData(reportId: "new", index: 0)?.count, 2048)
    }

    // MARK: - Where it lives

    /// Application Support, never Caches: the system empties Caches when the disk fills up, and
    /// a queued report would vanish with it.
    func testTheDefaultOutboxIsInApplicationSupportNotInCaches() throws {
        let outbox = try XCTUnwrap(FeedbackOutbox.defaultDirectory())
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        XCTAssertEqual(
            outbox.standardizedFileURL.path,
            support.appendingPathComponent("CatchDev/outbox").standardizedFileURL.path
        )
        XCTAssertFalse(outbox.standardizedFileURL.path.hasPrefix(caches.standardizedFileURL.path + "/"))
    }

    /// A queued report holds a user's words, email and screenshots. It is waiting to be sent,
    /// not to be kept: it stays out of iCloud and device backups.
    func testTheOutboxFolderIsExcludedFromBackupsOnceAReportIsQueued() throws {
        let outbox = FeedbackOutbox(directory: dir)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(64)])

        // A fresh URL: resource values are cached on the URL they were first read from.
        let values = try URL(fileURLWithPath: dir.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    // MARK: - File protection

    /// Every file the outbox writes names its protection class, rather than taking the host
    /// app's default: never unprotected, and readable while the device is locked (after the
    /// first unlock), when a flush can still run.
    func testTheOutboxWritesWithUntilFirstUnlockProtection() {
        XCTAssertTrue(FeedbackOutbox.writeOptions.contains(.completeFileProtectionUntilFirstUserAuthentication))
        XCTAssertTrue(FeedbackOutbox.writeOptions.contains(.atomic), "and still atomically")
    }

    /// The same, read back from the disk, in the case where it matters: a host app whose
    /// default protection class is "complete". There, a file written with no class of its own
    /// is unreadable whenever the device is locked, and an entry a flush can't read looks
    /// corrupt to it.
    ///
    /// The outbox folder already exists, as one created by an older SDK version in such an app
    /// would: it has the host's class, and so would every file that doesn't name its own.
    ///
    /// Skipped where the volume doesn't keep protection classes.
    func testEveryOutboxFileIsReadableAfterFirstUnlockEvenInAHostThatDefaultsToComplete() throws {
        let root = try directoryWithCompleteProtection().appendingPathComponent("outbox", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(protection(of: root), .complete, "precondition: the existing folder has the host's class")

        let outbox = FeedbackOutbox(directory: root)
        try outbox.enqueue(
            report(id: "a", time: "t1", image: Data([0xFF, 0xD8])), blobs: [blob(64)],
            destination: destination(key: "ck_a")
        )
        outbox.recordAttachmentAttempt(reportId: "a")
        outbox.markUploaded(reportId: "a", blobIndex: 0, attachment: uploadedRef) // rewrites the descriptor
        try outbox.enqueue(report(id: "b", time: "t2"), blobs: [blob(64)])
        XCTAssertEqual(outbox.adoptEntriesWithoutDestination(destination(key: "ck_a")), 1)

        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var names: Set<String> = []
        for case let file as URL in files where !file.hasDirectoryPath {
            XCTAssertEqual(
                protection(of: file), .completeUntilFirstUserAuthentication,
                "\(file.path.dropFirst(root.path.count))"
            )
            names.insert(file.lastPathComponent)
        }
        XCTAssertEqual(
            names,
            ["report.json", "destination.json", "screenshot.jpg", "attachment-attempts.json", "0.json", "0.bin"],
            "every kind of file the outbox writes was checked"
        )
    }

    /// A folder the outbox creates itself gets the class too, so anything made inside it
    /// starts from that rather than from the host's default.
    func testAnOutboxFolderTheSDKCreatesIsProtectedUntilFirstUnlock() throws {
        let root = try directoryWithCompleteProtection().appendingPathComponent("outbox", isDirectory: true)
        let outbox = FeedbackOutbox(directory: root)
        try outbox.enqueue(report(id: "a", time: "t1"), blobs: [blob(64)])

        XCTAssertEqual(protection(of: root), .completeUntilFirstUserAuthentication)
        XCTAssertEqual(protection(of: root.appendingPathComponent("a/blobs")), .completeUntilFirstUserAuthentication)
    }

    private func protection(of url: URL) -> FileProtectionType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType
    }

    /// What a host app that sets "complete" as its default protection looks like from inside:
    /// a folder with that class, which everything created in it inherits.
    private func directoryWithCompleteProtection() throws -> URL {
        let host = dir.appendingPathComponent("host-container", isDirectory: true)
        let probe = host.appendingPathComponent("probe")
        do {
            try FileManager.default.createDirectory(
                at: host, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            try Data("x".utf8).write(to: probe)
        } catch {
            // No such class here, or its key isn't available (a machine nobody is logged in to).
            throw XCTSkip("can't create a file with complete protection here: \(error)")
        }
        try XCTSkipUnless(
            protection(of: probe) == .complete,
            "this volume doesn't keep data-protection classes (got \(String(describing: protection(of: probe))))"
        )
        try FileManager.default.removeItem(at: probe)
        return host
    }

    func testHalfWrittenEntryWithoutReportJSONIsPrunedOnNextEnqueue() throws {
        let outbox = FeedbackOutbox(directory: dir, maxEntries: 50)
        try outbox.enqueue(report(id: "a", time: "2026-01-01"))
        // Simulate a crash between writing the blobs and writing report.json.
        let orphan = dir.appendingPathComponent("orphan/blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: orphan.appendingPathComponent("0.bin"))

        try outbox.enqueue(report(id: "b", time: "2026-01-02"))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: dir.appendingPathComponent("orphan").path),
            "an entry with no decodable report.json must not linger on disk"
        )
        XCTAssertEqual(outbox.pending().map(\.report.reportId), ["a", "b"])
    }
}

/// A disk that can be made to fail on demand, for the outbox's "the write didn't land" paths.
///
/// They cannot be reached with POSIX permissions: a directory mode that fails the *write* fails
/// the *delete* just the same (both need write access to the directory), so the read-only trick
/// keeps the blob bytes for the wrong reason and would pass against the very bug it is meant to
/// catch. A real disk-full failure lets the delete succeed — which is exactly how the old code
/// managed to lose the reference AND the bytes.
private final class ScriptedWriter {
    /// Fail every write (a full disk).
    var failEveryWrite = false
    /// Or fail selectively, by destination.
    var failWrite: (URL) -> Bool = { _ in false }
    /// Run *inside* a write, before the bytes land — a seam for "what does the rest of the outbox
    /// see while a slow write is in progress?".
    var onWrite: (URL) -> Void = { _ in }

    struct DiskFull: Error {}

    func write(_ data: Data, to url: URL) throws {
        guard !failEveryWrite, !failWrite(url) else { throw DiskFull() }
        onWrite(url)
        try data.write(to: url, options: .atomic)
    }
}
