import XCTest
@testable import CatchDev

/// `CatchDev.traceparent()`: the W3C Trace Context header value an app sends with its own
/// requests, and the trace id a report carries, so that Catch can link the two.
///
/// One trace per screen visit: the trail of visited screens starts one each time it adds a
/// screen, `reset()` starts one, and nothing else does. The span id is new on every call.
final class TraceTests: RecordingBackendTestCase {
    private let endpoint = URL(string: "https://api.example.com")!
    private let traceparentPattern = "^00-[0-9a-f]{32}-[0-9a-f]{16}-0[01]$"

    // MARK: - The header value

    func testTraceparentIsVersionTraceIdSpanIdAndFlags() throws {
        let sdk = makeSDK(outbox: nil)
        let value = sdk.traceparent(sampled: true)

        XCTAssertEqual(value.count, 55)
        XCTAssertNotNil(value.range(of: "^00-[0-9a-f]{32}-[0-9a-f]{16}-01$", options: .regularExpression), value)
        XCTAssertEqual(traceId(in: value), sdk.currentTraceId, "the trace id is the current trace")
    }

    func testNotSampledSetsTheFlagsTo00() {
        let sdk = makeSDK(outbox: nil)
        let sampled = sdk.traceparent(sampled: true)
        let notSampled = sdk.traceparent(sampled: false)

        XCTAssertTrue(sampled.hasSuffix("-01"), sampled)
        XCTAssertTrue(notSampled.hasSuffix("-00"), notSampled)
        XCTAssertEqual(traceId(in: notSampled), traceId(in: sampled), "the same trace either way")
    }

    /// `CatchDev.traceparent()` is the sampled one.
    func testThePublicCallsAreSampledAndNot() {
        XCTAssertTrue(matches(CatchDev.traceparent(), "^00-[0-9a-f]{32}-[0-9a-f]{16}-01$"))
        XCTAssertTrue(matches(CatchDev.traceparent(sampled: false), "^00-[0-9a-f]{32}-[0-9a-f]{16}-00$"))
    }

    /// All zeros is the one id the standard forbids. The numbers here are zeros first.
    func testAnIdOfAllZerosIsDrawnAgain() {
        XCTAssertEqual(TraceContext.newTraceId(random: given([0, 0, 0, 5])), "00000000000000000000000000000005")
        XCTAssertEqual(TraceContext.newSpanId(random: given([0, 0, 0xABC])), "0000000000000abc")
    }

    func testIdsAreLowercaseHexOfTheirLength() {
        XCTAssertEqual(
            TraceContext.newTraceId(random: given([0xFEDC_BA98_7654_3210, 0x0123_4567_89AB_CDEF])),
            "fedcba98765432100123456789abcdef"
        )
        XCTAssertEqual(TraceContext.newSpanId(random: given([0xFFFF_FFFF_FFFF_FFFF])), "ffffffffffffffff")

        for _ in 0..<1000 {
            let trace = TraceContext.newTraceId()
            let span = TraceContext.newSpanId()
            XCTAssertNotNil(trace.range(of: "^[0-9a-f]{32}$", options: .regularExpression), trace)
            XCTAssertNotNil(span.range(of: "^[0-9a-f]{16}$", options: .regularExpression), span)
            XCTAssertNotEqual(trace, String(repeating: "0", count: 32))
            XCTAssertNotEqual(span, String(repeating: "0", count: 16))
        }
    }

    func testEveryCallHasANewSpanIdInTheSameTrace() {
        let sdk = makeSDK(outbox: nil)
        let values = (0..<200).map { _ in sdk.traceparent(sampled: true) }

        XCTAssertEqual(Set(values.map(traceId(in:))), [sdk.currentTraceId])
        XCTAssertEqual(Set(values.map(spanId(in:))).count, 200, "a span id is never handed out twice")
    }

    // MARK: - One trace per screen visit

    func testTheTraceStaysUntilTheTrailAddsAScreenAndTheNewBreadcrumbCarriesTheNewOne() throws {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        let first = sdk.currentTraceId
        XCTAssertEqual(traceId(in: sdk.traceparent(sampled: true)), first)
        XCTAssertEqual(traceId(in: sdk.traceparent(sampled: true)), first, "no screen added: the same trace")

        // The first screen's requests, made in `viewDidLoad`, carried the trace there was: it keeps it.
        sdk.recordBreadcrumb(screen: "Home")
        XCTAssertEqual(sdk.currentTraceId, first, "the first screen takes the trace there was")

        sdk.recordBreadcrumb(screen: "Detail")
        let detail = sdk.currentTraceId
        XCTAssertNotEqual(detail, first, "a screen added after it: a new trace")
        XCTAssertEqual(traceId(in: sdk.traceparent(sampled: true)), detail)

        let trail = sdk.trailSnapshot
        XCTAssertEqual(trail.map(\.screen), ["Home", "Detail"])
        XCTAssertEqual(trail.map(\.traceId), [first, detail], "each breadcrumb carries the trace of its visit")
    }

    func testAScreenTheTrailLeavesOutStartsNoTrace() {
        let sdk = makeSDK(outbox: nil)
        let screen = NSObject()

        // Before `start` nothing is added to the trail.
        sdk.recordBreadcrumb(screen: "Welcome", given: screen)
        let beforeStart = sdk.currentTraceId
        XCTAssertEqual(sdk.breadcrumbScreens, [], "precondition")
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        XCTAssertEqual(sdk.currentTraceId, beforeStart, "starting is no visit")

        sdk.recordBreadcrumb(screen: "Home", of: screen)
        let home = sdk.currentTraceId
        XCTAssertEqual(home, beforeStart, "the first screen takes the trace there was")

        // The same screen again, under the same name, is not added.
        sdk.recordBreadcrumb(screen: "Home", of: screen)
        XCTAssertEqual(sdk.breadcrumbScreens, ["Home"], "precondition")
        XCTAssertEqual(sdk.currentTraceId, home, "the same screen again: the same trace")

        // With automatic breadcrumbs off, a screen the app doesn't name is not added.
        sdk.isAutomaticBreadcrumbsEnabled = false
        sdk.recordBreadcrumb(screen: "Detail", of: NSObject())
        XCTAssertEqual(sdk.breadcrumbScreens, ["Home"], "precondition")
        XCTAssertEqual(sdk.currentTraceId, home)
    }

    /// Inbox opens Compose as a sheet, the user sends and closes it, then opens Compose again. The
    /// second Compose is a new view controller, often where the first was: it is a visit of its
    /// own, or a report from it would be linked to the first one's server errors.
    func testASheetClosedAndOpenedAgainStartsATraceOfItsOwn() {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        let inbox = NSObject()
        sdk.recordBreadcrumb(screen: "Inbox", of: inbox)
        var compose: NSObject? = NSObject()
        sdk.recordBreadcrumb(screen: "Compose", of: compose)
        let firstVisit = sdk.currentTraceId
        compose = nil

        sdk.recordBreadcrumb(screen: "Compose", of: NSObject())

        XCTAssertNotEqual(sdk.currentTraceId, firstVisit)
        XCTAssertEqual(sdk.breadcrumbScreens, ["Inbox", "Compose", "Compose"])
    }

    /// A signed-out user's requests and the next user's must not share a trace.
    func testResetStartsANewTrace() {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.recordBreadcrumb(screen: "AliceInbox")
        let alices = sdk.currentTraceId

        sdk.reset()

        let signedOut = sdk.currentTraceId
        XCTAssertNotEqual(signedOut, alices)
        XCTAssertNotEqual(traceId(in: sdk.traceparent(sampled: true)), alices)

        // The screen that shows next is the first of a new trail: it takes that trace.
        sdk.recordBreadcrumb(screen: "SignIn")
        XCTAssertEqual(sdk.currentTraceId, signedOut)
        XCTAssertEqual(sdk.trailSnapshot.map(\.traceId), [signedOut])
    }

    func testTraceparentWorksBeforeStart() {
        let sdk = makeSDK(outbox: nil)
        let value = sdk.traceparent(sampled: true)
        XCTAssertNotNil(value.range(of: traceparentPattern, options: .regularExpression), value)
        XCTAssertEqual(traceId(in: value), sdk.currentTraceId)
    }

    // MARK: - What a report carries

    /// The reporter takes the trace as it opens, with the screenshot and the screen's name. The
    /// app can show other screens before the report is sent (the Record flow is made for that).
    func testAReportCarriesTheTraceOfWhenTheReporterOpenedNotOfWhenItIsSent() throws {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.recordBreadcrumb(screen: "Cart")
        let opened = sdk.currentTraceId
        sdk.recordBreadcrumb(screen: "Checkout") // the user went on before sending
        XCTAssertNotEqual(sdk.currentTraceId, opened, "precondition")

        let sent = expectation(description: "sent")
        sdk.submit(message: "The total is wrong", imageData: nil, screenName: "Cart", traceId: opened) { _ in
            sent.fulfill()
        }
        wait(for: [sent], timeout: 5)

        let body = try XCTUnwrap(backend.reports.first).body
        XCTAssertEqual(field("traceId", in: body), opened)
    }

    /// A report sent without one (from the emptied reporter that `reset()` leaves under the app's
    /// own screen) carries none, though there is a trace by then: it is the next user's, and the
    /// report is about no screen of theirs. Its trail still carries the traces of its screens.
    func testAReportSentWithoutATraceCarriesNone() throws {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.recordBreadcrumb(screen: "Sign in")

        submit(sdk, "no trace given")

        let body = try XCTUnwrap(backend.reports.first).body
        XCTAssertNil(field("traceId", in: body))
        XCTAssertTrue(body.contains(sdk.currentTraceId), "the trail's screen carries its own")
    }

    /// The trace leads to the server's errors from that visit, so it says as much about where the
    /// user was as the screen's name: a report that leaves the screen out leaves its trace out too,
    /// the one the reporter opened with and the current one. The breadcrumbs keep theirs.
    func testAReportThatLeavesTheScreenOutLeavesItsTraceOut() throws {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.recordBreadcrumb(screen: "Cart")
        let cart = sdk.currentTraceId

        for (sentBefore, opened) in [cart, nil].enumerated() {
            let sent = expectation(description: "sent")
            sdk.submit(message: "Leave the screen out", imageData: nil, screenName: "Cart", traceId: opened,
                       excludedDiagnostics: [.screen]) { _ in sent.fulfill() }
            wait(for: [sent], timeout: 5)

            XCTAssertEqual(backend.reports.count, sentBefore + 1)
            let body = try XCTUnwrap(backend.reports.last).body
            XCTAssertNil(field("screenName", in: body))
            XCTAssertNil(field("traceId", in: body), "opened with \(opened ?? "none")")
            XCTAssertEqual(try breadcrumbs(in: body).map { $0["traceId"] }, [cart])
        }
    }

    func testEachBreadcrumbInTheReportCarriesItsTrace() throws {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        sdk.recordBreadcrumb(screen: "Home")
        let home = sdk.currentTraceId
        sdk.recordBreadcrumb(screen: "Detail")
        let detail = sdk.currentTraceId

        submit(sdk, "with a trail", traceId: sdk.currentTraceId) // as the reporter opened on Detail

        let crumbs = try breadcrumbs(in: try XCTUnwrap(backend.reports.first).body)
        XCTAssertEqual(crumbs.map { $0["screen"] }, ["Home", "Detail"])
        XCTAssertEqual(crumbs.map { $0["traceId"] }, [home, detail])
        XCTAssertEqual(field("traceId", in: try XCTUnwrap(backend.reports.first).body), detail,
                       "the report and the screen it was sent from share one trace")
    }

    /// The current trace is never written to disk, but a queued report keeps its own: sent after
    /// a relaunch, it carries the trace and the breadcrumbs it was submitted with.
    func testAQueuedReportKeepsItsTraceThroughTheOutbox() throws {
        let directory = tempDirectory()
        let first = makeSDK(outbox: FeedbackOutbox(directory: directory))
        backend.offline = true
        first.configure(apiKey: "ck", endpoint: endpoint)
        first.recordBreadcrumb(screen: "Cart")
        let opened = first.currentTraceId
        let cart = first.trailSnapshot.map(\.traceId)
        let sent = expectation(description: "queued")
        var outcome: Result<CatchDev.SubmissionOutcome, Error>?
        first.submit(message: "QUEUED-WITH-A-TRACE", imageData: nil, traceId: opened) {
            outcome = $0
            sent.fulfill()
        }
        wait(for: [sent], timeout: 5)
        guard case .success(.queued) = outcome else { return XCTFail("not queued: \(String(describing: outcome))") }
        waitForFlush(first)
        backend.offline = false

        let outbox = FeedbackOutbox(directory: directory)
        let relaunched = makeSDK(outbox: outbox) // a new process, with a trace of its own
        relaunched.configure(apiKey: "ck", endpoint: endpoint)
        relaunched.recordBreadcrumb(screen: "Home")
        waitUntil("it is delivered") { outbox.count == 0 && !relaunched.isFlushInProgress }

        let body = try XCTUnwrap(backend.reports.first).body
        XCTAssertTrue(body.contains("QUEUED-WITH-A-TRACE"))
        XCTAssertEqual(field("traceId", in: body), opened)
        XCTAssertNotEqual(field("traceId", in: body), relaunched.currentTraceId)
        XCTAssertEqual(try breadcrumbs(in: body).map { $0["traceId"] }, cart)
    }

    /// What an SDK older than 0.1.13 left in the outbox has no trace. It is still read, and sent
    /// without one.
    func testAReportQueuedBeforeTracesIsReadAndSentWithoutOne() throws {
        let json = """
        {"message":"QUEUED-BY-0.1.12","type":"feedback","sdk":"catchdev-apple","sdkVersion":"0.1.12",
         "time":"2026-12-16T10:00:00.000Z","reportId":"legacy","metadata":{},
         "breadcrumbs":[{"screen":"Home","time":"2026-12-16T09:59:00.000Z"}],"sessionId":"ses_0123456789abcdef",
         "failedRequests":[],"attachments":[],"imageContentType":"image/jpeg"}
        """
        let report = try JSONDecoder().decode(FeedbackReport.self, from: Data(json.utf8))
        XCTAssertNil(report.traceId)
        XCTAssertEqual(report.breadcrumbs.map(\.traceId), [nil])

        let request = FeedbackClient(boundaryProvider: { "B" })
            .makeRequest(report: report, configuration: Configuration(apiKey: "ck", endpoint: endpoint))
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertNil(field("traceId", in: body))
        XCTAssertEqual(try breadcrumbs(in: body), [["screen": "Home", "time": "2026-12-16T09:59:00.000Z"]])
    }

    // MARK: - Threads

    /// An app asks for a `traceparent` from whichever thread builds its request, while the main
    /// thread adds screens.
    func testTraceparentFromManyThreadsAtOnce() {
        let sdk = makeSDK(outbox: nil)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        let lock = NSLock()
        var values: [String] = []

        DispatchQueue.concurrentPerform(iterations: 2000) { index in
            if index % 10 == 0 {
                sdk.recordBreadcrumb(screen: "S\(index)")
            } else if index % 10 == 1 {
                sdk.reset()
            } else {
                let value = sdk.traceparent(sampled: index % 2 == 0)
                lock.lock(); values.append(value); lock.unlock()
            }
        }

        XCTAssertEqual(values.count, 1600)
        for value in values {
            XCTAssertNotNil(value.range(of: traceparentPattern, options: .regularExpression), value)
        }
        XCTAssertEqual(Set(values.map(spanId(in:))).count, values.count, "no span id twice")
        let trail = sdk.trailSnapshot
        if let newest = trail.last {
            XCTAssertEqual(newest.traceId, sdk.currentTraceId, "the trace is the newest screen's")
        }
        XCTAssertEqual(Set(trail.compactMap(\.traceId)).count, trail.count, "one trace per screen")
    }

    // MARK: - Objective-C

    /// `[CDVCatchDev traceparent]` and `[CDVCatchDev traceparentSampled:NO]`.
    func testTraceparentIsThereForObjectiveC() throws {
        let objcClass: AnyClass = try XCTUnwrap(NSClassFromString("CDVCatchDev"))
        let sampled = NSSelectorFromString("traceparent")
        let either = NSSelectorFromString("traceparentSampled:")
        XCTAssertTrue((objcClass as AnyObject).responds(to: sampled))
        XCTAssertTrue((objcClass as AnyObject).responds(to: either))

        let value = (objcClass as AnyObject).perform(sampled)?.takeUnretainedValue() as? String
        XCTAssertTrue(matches(value ?? "", "^00-[0-9a-f]{32}-[0-9a-f]{16}-01$"), String(describing: value))

        typealias TraceparentSampled = @convention(c) (AnyObject, Selector, Bool) -> NSString
        let implementation = try XCTUnwrap(class_getMethodImplementation(object_getClass(objcClass), either))
        let call = unsafeBitCast(implementation, to: TraceparentSampled.self)
        XCTAssertTrue(String(call(objcClass, either, false)).hasSuffix("-00"))
        XCTAssertTrue(String(call(objcClass, either, true)).hasSuffix("-01"))
    }

    // MARK: - Helpers

    /// A source of random numbers that gives `values`, in order.
    private func given(_ values: [UInt64]) -> () -> UInt64 {
        var values = values
        return { values.removeFirst() }
    }

    private func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }

    private func traceId(in traceparent: String) -> String { part(1, of: traceparent) }

    private func spanId(in traceparent: String) -> String { part(2, of: traceparent) }

    /// The `index`th part of a `traceparent`, or "" when there is none (so a bad value fails a
    /// test instead of crashing it).
    private func part(_ index: Int, of traceparent: String) -> String {
        let parts = traceparent.split(separator: "-", omittingEmptySubsequences: false)
        return parts.indices.contains(index) ? String(parts[index]) : ""
    }

    /// The value of the multipart field `name`, or `nil` when the body has none.
    private func field(_ name: String, in body: String) -> String? {
        guard let start = body.range(of: "name=\"\(name)\"\r\n\r\n"),
              let end = body[start.upperBound...].range(of: "\r\n") else { return nil }
        return String(body[start.upperBound..<end.lowerBound])
    }

    /// The breadcrumbs in the body's `meta` field.
    private func breadcrumbs(in body: String) throws -> [[String: String]] {
        let meta = try XCTUnwrap(field("meta", in: body), "no meta")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(meta.utf8)) as? [String: Any])
        return try XCTUnwrap(object["catchdev.breadcrumbs"] as? [[String: String]])
    }
}
