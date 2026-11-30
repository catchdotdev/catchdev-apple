import XCTest
@testable import CatchDev

/// The API answers 429 with `retry-after` (seconds) when a key, or one device within it, sends
/// too much. The SDK must wait, never spin, and never send sooner than that: after a 429 no
/// flush and no new report contacts the server until the wait is over, a relaunch keeps
/// waiting, and the upload-URL request is held to the same rule as the report.
final class RetryAfterTests: RecordingBackendTestCase {
    private let endpoint = URL(string: "https://api.example.com")!

    /// An SDK over `outbox` and `clock`, started, its first flush over.
    private func startedSDK(outbox: FeedbackOutbox, clock: ManualClock) -> CatchDev {
        let sdk = makeSDK(outbox: outbox, clock: clock)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)
        return sdk
    }

    private func refuseReports(retryAfter: String?) {
        backend.tooManyRequests = .init(path: "/feedback/report", retryAfter: retryAfter)
    }

    /// Flush, and wait until whatever it was going to send has arrived.
    private func flush(_ sdk: CatchDev) {
        sdk.flushPending()
        waitForFlush(sdk)
    }

    func testAFlushInsideTheWaitSendsNothingAndTheFirstOneAfterItDelivers() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "120")

        guard case .success(.queued) = submit(sdk, "sent into a 429") else {
            return XCTFail("a 429 keeps the report queued")
        }
        XCTAssertEqual(backend.reports.count, 1)
        backend.tooManyRequests = nil // the server would take it now: only the wait holds it back

        clock.advance(seconds: 119)
        flush(sdk)
        XCTAssertEqual(backend.hits.count, 1, "a flush 119 s into a 120 s wait must not contact the server")
        XCTAssertEqual(outbox.count, 1)

        clock.advance(seconds: 1)
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 2, "the first flush once the wait is over sends it")
        XCTAssertEqual(outbox.count, 0)
    }

    /// A report written during the wait is saved for later, and nothing is sent for it either.
    func testAReportSubmittedDuringTheWaitIsSavedAndNotSent() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "60")
        submit(sdk, "refused")
        backend.tooManyRequests = nil

        clock.advance(seconds: 30)
        guard case .success(.queued) = submit(sdk, "written during the wait", blobs: [screenshot()]) else {
            return XCTFail("a report written during the wait is saved for later")
        }
        XCTAssertEqual(backend.hits.count, 1, "not even its upload URL is asked for")
        XCTAssertEqual(outbox.count, 2)

        clock.advance(seconds: 30)
        flush(sdk)
        XCTAssertEqual(outbox.count, 0, "both go out once the wait is over")
        XCTAssertEqual(backend.reports.count, 3)
    }

    /// The wait is on disk: an app killed and opened again inside it still waits.
    func testTheWaitOutlastsARelaunch() throws {
        let directory = tempDirectory()
        let clock = ManualClock()
        let before = startedSDK(outbox: FeedbackOutbox(directory: directory), clock: clock)
        refuseReports(retryAfter: "300")
        submit(before, "queued before the relaunch")
        backend.tooManyRequests = nil

        // A minute later the app is opened again: a new outbox over the same folder, a new SDK,
        // and `start`, which flushes.
        clock.advance(seconds: 60)
        let outbox = FeedbackOutbox(directory: directory)
        let after = startedSDK(outbox: outbox, clock: clock)
        XCTAssertEqual(backend.reports.count, 1, "the relaunch must keep waiting")
        XCTAssertEqual(outbox.count, 1)

        clock.advance(seconds: 240)
        flush(after)
        XCTAssertEqual(backend.reports.count, 2)
        XCTAssertEqual(outbox.count, 0)
    }

    /// A broken server or a proxy can ask for anything. The SDK waits an hour at most.
    func testAWaitOfAWeekIsCutToAnHour() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "604800")
        submit(sdk, "asked to wait a week")
        backend.tooManyRequests = nil

        clock.advance(seconds: 3599)
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 1, "still inside the hour")

        clock.advance(seconds: 1)
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 2, "an hour is the most it waits")
        XCTAssertEqual(outbox.count, 0)
    }

    /// A 429 whose `retry-after` is missing, or isn't a number of seconds, asks for no wait: the
    /// report stays queued and the next flush sends it, as after any failed send.
    func testAMissingOrUnreadableRetryAfterIsIgnored() throws {
        for header in [nil, "", "soon", "-5", "1.5", "Fri, 31 Dec 2027 23:59:59 GMT"] as [String?] {
            let name = header.map { "\"\($0)\"" } ?? "missing"
            let outbox = FeedbackOutbox(directory: tempDirectory())
            let sdk = startedSDK(outbox: outbox, clock: ManualClock())
            refuseReports(retryAfter: header)
            guard case .success(.queued) = submit(sdk, "retry-after \(name)") else {
                XCTFail("a 429 keeps the report queued (retry-after \(name))")
                continue
            }
            backend.tooManyRequests = nil
            flush(sdk)
            XCTAssertEqual(outbox.count, 0, "retry-after \(name) must not hold the report back")
        }
    }

    /// Upload URLs are rate-limited too. After a 429 there the delivery asks the server for
    /// nothing more, not the next upload URL and not the report. And the attempt doesn't count
    /// toward giving up on the attachments: it never reached the server.
    func testA429OnAnUploadURLHoldsBackTheRestOfTheDelivery() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        backend.tooManyRequests = .init(path: "/feedback/upload-url", retryAfter: "60")

        let outcome = submit(sdk, "two screenshots", blobs: [screenshot(), screenshot()])
        guard case .success(.queued(let reportId)) = outcome else {
            return XCTFail("a 429 on an upload URL keeps the report queued, got \(outcome)")
        }
        XCTAssertEqual(
            backend.hits.map(\.path), ["/api/v1/feedback/upload-url"],
            "after the 429 nothing more is asked of the server"
        )
        XCTAssertEqual(outbox.attachmentAttempts(reportId: reportId), 0)
        backend.tooManyRequests = nil

        clock.advance(seconds: 59)
        flush(sdk)
        XCTAssertEqual(backend.hits.count, 1, "nothing during the wait")

        clock.advance(seconds: 1)
        flush(sdk)
        XCTAssertEqual(outbox.count, 0, "delivered once the wait is over")
        XCTAssertEqual(backend.uploads.count, 2)
        XCTAssertEqual(backend.reports.count, 1)
    }

    /// A 429 on an upload URL with no `retry-after` the SDK can read records no wait, but it
    /// still ends that delivery: not the next upload URL, not the report, and the attempt isn't
    /// counted toward giving up on the attachments. The next flush tries again. It used to ask
    /// for the next upload URL, post the report and count the attempt.
    func testA429WithoutRetryAfterOnAnUploadURLStopsTheDeliveryAndCountsNothing() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = startedSDK(outbox: outbox, clock: ManualClock())
        backend.tooManyRequests = .init(path: "/feedback/upload-url", retryAfter: nil)

        let outcome = submit(sdk, "two screenshots", blobs: [screenshot(), screenshot()])
        guard case .success(.queued(let reportId)) = outcome else {
            return XCTFail("a 429 on an upload URL keeps the report queued, got \(outcome)")
        }
        XCTAssertEqual(
            backend.hits.map(\.path), ["/api/v1/feedback/upload-url"],
            "after the 429 nothing more is asked of the server"
        )
        XCTAssertEqual(outbox.attachmentAttempts(reportId: reportId), 0)
        backend.tooManyRequests = nil

        flush(sdk) // no wait was recorded: the next flush goes ahead
        XCTAssertEqual(outbox.count, 0)
        XCTAssertEqual(backend.reports.count, 1)
        XCTAssertEqual(backend.uploads.count, 2)
    }

    /// The device clock is corrected while a capped wait runs. A small step back (NTP adjusting
    /// it by moments) leaves the wait in place: it used to void it, a whole hour's wait for a
    /// millisecond. A step back of more than a minute ends it: the wait would then end more than
    /// an hour and a minute away, further than any wait can, so it holds nothing. No wait holds
    /// more than about an hour from now, whatever the clock does.
    func testACappedWaitSurvivesASmallClockStepBackAndALargeOneCannotStretchIt() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "604800") // capped: an hour
        submit(sdk, "asked to wait a week")
        backend.tooManyRequests = nil

        clock.advance(seconds: -0.001)
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 1, "a millisecond back: still waiting")
        clock.advance(seconds: -45)
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 1, "under a minute back: still waiting")

        clock.advance(seconds: -30) // 75 s back in all: the hour would end 61 min 15 s away
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 2, "more than a minute back: the wait can't be stretched, and holds nothing")
        XCTAssertEqual(outbox.count, 0)
    }

    /// What a clock step does to a short wait, as it is. The wait runs on the device's clock, so
    /// a step back of half an hour makes a 60 s wait hold for about half an hour more. It never
    /// holds more than about an hour from now: a step back past that ends it early, and the
    /// next flush sends sooner than the server asked.
    func testAClockStepBackCanStretchAShortWaitButNeverPastAnHourFromNow() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "60")
        submit(sdk, "asked to wait a minute")
        backend.tooManyRequests = nil

        clock.advance(seconds: -30 * 60) // set back half an hour
        clock.advance(seconds: 61)       // and the server's minute is over
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 1, "the wait runs on the clock: about 29 minutes still to go")

        clock.advance(seconds: -40 * 60) // set back 40 minutes more: the wait would end 70 minutes away
        flush(sdk)
        XCTAssertEqual(backend.reports.count, 2, "past an hour and a minute away, the wait holds nothing")
    }

    /// A clock set back a day doesn't hold a 2-minute wait for a day: a wait that would end more
    /// than an hour and a minute away holds nothing, so this one ends early.
    func testAClockSetBackDoesNotStretchTheWait() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = startedSDK(outbox: outbox, clock: clock)
        refuseReports(retryAfter: "120")
        submit(sdk, "refused just before the clock was set back")
        backend.tooManyRequests = nil

        clock.advance(seconds: -24 * 60 * 60) // someone sets the device a day back
        flush(sdk)
        XCTAssertEqual(outbox.count, 0, "a wait recorded in the future is not one the server asked for")
    }

    /// Two requests in flight can both be answered 429. A shorter wait in the second answer must
    /// not cut the first one short; a longer one extends it.
    func testAShorterAnswerDoesNotCutAWaitShort() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let destination = OutboxDestination(configuration: Configuration(apiKey: "ck", endpoint: endpoint))
        let start = Date()
        func waitEnds(at seconds: TimeInterval) -> TimeInterval? {
            outbox.notBefore(destination, now: start.addingTimeInterval(seconds))?.timeIntervalSince(start)
        }

        outbox.setNotBefore(seconds: 120, for: destination, now: start)
        outbox.setNotBefore(seconds: 30, for: destination, now: start.addingTimeInterval(10))
        XCTAssertEqual(try XCTUnwrap(waitEnds(at: 60)), 120, accuracy: 0.01, "the first answer's 120 s still hold")

        outbox.setNotBefore(seconds: 300, for: destination, now: start.addingTimeInterval(60))
        XCTAssertEqual(try XCTUnwrap(waitEnds(at: 200)), 360, accuracy: 0.01, "a longer answer extends the wait")
        XCTAssertNil(waitEnds(at: 360), "and it ends when that one does")
    }

    /// A wait belongs to one key and endpoint: it doesn't hold another key, or the same key at
    /// another endpoint, and a 429 for another key doesn't wipe it.
    func testAWaitBelongsToItsOwnKeyAndEndpoint() {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let a = OutboxDestination(configuration: Configuration(apiKey: "ck_a", endpoint: endpoint))
        let b = OutboxDestination(configuration: Configuration(apiKey: "ck_b", endpoint: endpoint))
        let elsewhere = OutboxDestination(
            configuration: Configuration(apiKey: "ck_a", endpoint: URL(string: "https://eu.example.com")!)
        )
        let start = Date()

        outbox.setNotBefore(seconds: 300, for: a, now: start)
        XCTAssertNil(outbox.notBefore(b, now: start), "another key isn't held")
        XCTAssertNil(outbox.notBefore(elsewhere, now: start), "nor the same key at another endpoint")

        outbox.setNotBefore(seconds: 60, for: b, now: start.addingTimeInterval(10))
        XCTAssertNotNil(outbox.notBefore(a, now: start.addingTimeInterval(20)), "another key's 429 doesn't wipe this one's wait")
        XCTAssertNotNil(outbox.notBefore(b, now: start.addingTimeInterval(20)))
    }

    /// The same, as an app uses it: one account's key is answered 429, the app switches to
    /// another account's key, and that one's reports go out. A 429 for the second key then
    /// leaves the first one's wait in place.
    func testOneKeysWaitNeitherHoldsNorWipesAnotherKeys() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let clock = ManualClock()
        let sdk = makeSDK(outbox: outbox, clock: clock)
        sdk.configure(apiKey: "ck_a", endpoint: endpoint)
        waitForFlush(sdk)
        refuseReports(retryAfter: "300")
        submit(sdk, "key A's, refused")
        backend.tooManyRequests = nil

        sdk.configure(apiKey: "ck_b", endpoint: endpoint)
        waitForFlush(sdk)
        guard case .success(.delivered) = submit(sdk, "key B's") else {
            return XCTFail("key A's wait must not hold key B's report")
        }

        refuseReports(retryAfter: "60")
        submit(sdk, "key B's, refused")
        backend.tooManyRequests = nil
        clock.advance(seconds: 120) // B's wait is over, A's isn't
        sdk.configure(apiKey: "ck_a", endpoint: endpoint) // back to key A: `start` flushes its queue
        waitForFlush(sdk)
        XCTAssertEqual(
            backend.reports.filter { $0.key == "ck_a" }.count, 1,
            "key A still waits: B's 429 didn't wipe its wait"
        )
    }

    /// `reset()` deletes what belongs to the user. The wait is the server's answer to the app's
    /// key, which a sign-out doesn't change, so the next user's report waits for it too.
    func testResetLeavesTheServersWaitInPlace() throws {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = startedSDK(outbox: outbox, clock: ManualClock())
        refuseReports(retryAfter: "60")
        submit(sdk, "the first user's")
        backend.tooManyRequests = nil

        sdk.reset()

        guard case .success(.queued) = submit(sdk, "the next user's") else {
            return XCTFail("a report written during the wait is saved for later")
        }
        XCTAssertEqual(backend.reports.count, 1, "the next user's report waits too")
    }

    func testRetryAfterIsReadAsWholeSecondsAndCappedAtAnHour() {
        XCTAssertEqual(RetryAfter.seconds("60"), 60)
        XCTAssertEqual(RetryAfter.seconds(" 60 "), 60)
        XCTAssertEqual(RetryAfter.seconds("0"), 0)
        XCTAssertEqual(RetryAfter.seconds("3600"), 3600)
        XCTAssertEqual(RetryAfter.seconds("3601"), 3600)
        XCTAssertEqual(RetryAfter.seconds(String(repeating: "9", count: 400)), 3600)
        let unreadable: [String?] = [nil, "", " ", "soon", "-5", "+5", "1.5", "1e3", "60s", "٦٠", "Fri, 31 Dec 2027 23:59:59 GMT"]
        for value in unreadable {
            XCTAssertNil(RetryAfter.seconds(value), "\(value.map { "\"\($0)\"" } ?? "nil") is not a number of seconds")
        }

        func answer(_ status: Int, _ headers: [String: String]?) -> Error {
            TooManyRequests.failure(for: HTTPURLResponse(
                url: endpoint, statusCode: status, httpVersion: nil, headerFields: headers
            ))
        }
        let now = Date()
        XCTAssertTrue(RetryAfter.holds(until: now.addingTimeInterval(30), now: now))
        XCTAssertFalse(RetryAfter.holds(until: now, now: now), "a wait is over when its end comes")
        XCTAssertTrue(RetryAfter.holds(until: now.addingTimeInterval(3600 + 59.99), now: now), "within an hour and the clock margin")
        XCTAssertFalse(RetryAfter.holds(until: now.addingTimeInterval(3600 + 60.01), now: now), "further ahead than any wait can end")

        XCTAssertEqual((answer(429, ["retry-after": "60"]) as? TooManyRequests)?.retryAfter, 60)
        XCTAssertNotNil(answer(429, nil) as? TooManyRequests)
        XCTAssertNil((answer(429, nil) as? TooManyRequests)?.retryAfter)
        guard case CatchDevError.server(status: 503) = answer(503, ["retry-after": "60"]) else {
            return XCTFail("only a 429 holds the destination back")
        }
    }
}
