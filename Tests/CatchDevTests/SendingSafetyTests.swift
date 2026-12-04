import XCTest
@testable import CatchDev

/// Three guards around a send, each on the SDK as a whole:
/// - `start` refuses an endpoint that isn't https, loudly, and leaves the SDK not started;
/// - `submit` tells its caller the moment the report is safely on disk, which is what lets the
///   reporter stop holding its user behind "Sending report…";
/// - no log line, and no error handed to the app, carries the presigned upload URL.
final class SendingSafetyTests: RecordingBackendTestCase {
    private let endpoint = URL(string: "https://api.example.com")!

    // MARK: - start() and the endpoint

    func testStartRefusesAPlainHTTPEndpointLoudlyAndTheSDKStaysNotStarted() throws {
        let sdk = makeSDK(outbox: FeedbackOutbox(directory: tempDirectory()))

        XCTAssertFalse(sdk.configure(apiKey: "ck_secret_key", endpoint: URL(string: "http://api.example.com/v1?x=1")!))

        XCTAssertEqual(warnings.lines.count, 1, "logged even with debug logging off")
        let line = try XCTUnwrap(warnings.lines.first)
        XCTAssertTrue(line.contains("NOT started"), line)
        XCTAssertTrue(line.contains("https"), line)
        XCTAssertTrue(line.contains("api.example.com"), "which endpoint: \(line)")
        XCTAssertFalse(line.contains("ck_secret_key"), "never the key")
        XCTAssertFalse(line.contains("x=1"), "never the query string")

        guard case .failure(CatchDevError.notStarted) = submit(sdk, "x") else {
            return XCTFail("a submit after a refused start must fail as not started")
        }
        XCTAssertEqual(backend.hits, [], "nothing is sent anywhere")
    }

    func testStartRefusesEveryEndpointThatIsNeitherHTTPSNorThisDevice() {
        let sdk = makeSDK(outbox: nil)
        for refused in ["http://192.168.1.20:4000", "http://10.0.2.2:4000", "ws://localhost:4000", "api.example.com"] {
            XCTAssertFalse(sdk.configure(apiKey: "ck", endpoint: URL(string: refused)!), refused)
        }
        XCTAssertEqual(warnings.lines.count, 4)
        for accepted in ["https://api.example.com", "http://localhost:4000", "http://127.0.0.1:4000", "http://[::1]:4000"] {
            XCTAssertTrue(sdk.configure(apiKey: "ck", endpoint: URL(string: accepted)!), accepted)
        }
        XCTAssertTrue(sdk.configure(apiKey: "ck", endpoint: nil), "the default endpoint")
        XCTAssertEqual(Configuration.defaultEndpoint.scheme, "https")
        XCTAssertEqual(warnings.lines.count, 4, "an accepted endpoint logs nothing")
    }

    /// `start(apiKey:)`, the line every app has in it, names no server.
    func testWithNoEndpointAReportGoesToCatchsOwnServer() throws {
        let sdk = makeSDK(outbox: nil)
        XCTAssertTrue(sdk.configure(apiKey: "ck_live", endpoint: nil))

        submit(sdk, "hello")

        let report = try XCTUnwrap(backend.reports.first, "nothing was sent")
        XCTAssertEqual(report.host, "api.catch.dev")
        XCTAssertEqual(report.path, "/api/v1/feedback/report")
        XCTAssertEqual(report.key, "ck_live")
    }

    /// A refused `start` must not leave the SDK running on the key and endpoint of an earlier
    /// one: a report written for the new configuration would then go out under the old.
    func testARefusedStartDoesNotLeaveTheSDKOnThePreviousKey() {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        XCTAssertTrue(sdk.configure(apiKey: "ck_tenant_a", endpoint: endpoint))
        waitForFlush(sdk)

        XCTAssertFalse(sdk.configure(apiKey: "ck_tenant_b", endpoint: URL(string: "http://b.example.com")!))

        guard case .failure(CatchDevError.notStarted) = submit(sdk, "meant for tenant B") else {
            return XCTFail("expected not started")
        }
        sdk.flushPending()
        waitForFlush(sdk)
        XCTAssertEqual(backend.hits, [], "it must not be sent with tenant A's key")
        XCTAssertEqual(outbox.count, 0)
    }

    // MARK: - submit(onPersisted:)

    /// Called before `submit` returns and before any request: from that moment the outbox owns
    /// the delivery, so the reporter may let its user leave.
    func testOnPersistedIsCalledSynchronouslyOnceTheReportIsOnDisk() {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)

        var persisted = 0
        var onDiskWhenCalled = 0
        var requestsWhenCalled = -1
        let done = expectation(description: "completion")
        sdk.submit(
            message: "x", imageData: nil, pendingAttachments: [screenshot()],
            onPersisted: {
                persisted += 1
                onDiskWhenCalled = outbox.count
                requestsWhenCalled = self.backend.hits.count
            }
        ) { _ in done.fulfill() }

        // No waiting above this line.
        XCTAssertEqual(persisted, 1, "onPersisted must have run by the time submit returns")
        XCTAssertEqual(onDiskWhenCalled, 1, "and the entry was on disk when it did")
        XCTAssertEqual(requestsWhenCalled, 0, "before any network call")

        wait(for: [done], timeout: 5)
        XCTAssertEqual(persisted, 1, "exactly once")
    }

    /// The delivery outlives whoever submitted: with the completion's owner gone (the reporter
    /// closed with "Send in background"), the report still arrives and onFeedbackSent says so.
    func testAfterOnPersistedTheReportIsDeliveredWhetherOrNotAnyoneWaits() {
        let outbox = FeedbackOutbox(directory: tempDirectory())
        let sdk = makeSDK(outbox: outbox)
        sdk.configure(apiKey: "ck", endpoint: endpoint)
        waitForFlush(sdk)
        let delivered = expectation(description: "onFeedbackSent")
        sdk.onFeedbackSent = { result in
            XCTAssertEqual(try? result.get(), "fb_server")
            delivered.fulfill()
        }

        sdk.submit(message: "sent in the background", imageData: nil, pendingAttachments: [screenshot()]) { _ in }

        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(backend.reports.count, 1)
        XCTAssertEqual(outbox.count, 0)
    }

    /// Not called when nothing was written to disk: the report is then sent from memory, and
    /// closing the reporter on the strength of "it is saved" would be a lie.
    func testOnPersistedIsNotCalledWhenTheReportCouldNotBeWrittenToDisk() {
        struct DiskFull: Error {}
        let unwritable = FeedbackOutbox(directory: tempDirectory(), writeFile: { _, _ in throw DiskFull() })
        for (name, sdk) in [("no outbox", makeSDK(outbox: nil)), ("a full disk", makeSDK(outbox: unwritable))] {
            sdk.configure(apiKey: "ck", endpoint: endpoint)
            waitForFlush(sdk)
            var persisted = false
            let done = expectation(description: "completion: \(name)")
            sdk.submit(message: "x", imageData: nil, onPersisted: { persisted = true }) { result in
                if case .success(.delivered) = result {} else { XCTFail("\(name): still sent from memory, got \(result)") }
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
            XCTAssertFalse(persisted, name)
        }
    }

    func testOnPersistedIsNotCalledWhenTheSDKIsNotStarted() {
        let sdk = makeSDK(outbox: FeedbackOutbox(directory: tempDirectory()))
        var persisted = false
        let done = expectation(description: "completion")
        sdk.submit(message: "x", imageData: nil, onPersisted: { persisted = true }) { _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertFalse(persisted)
    }

    // MARK: - Nothing secret in a log line

    private let presignedURL = "https://storage.example.com/bucket/org_1/proj_1/feedback/uploads/abc.jpg"
        + "?X-Amz-Credential=AKIDEXAMPLE&X-Amz-Signature=SIGSECRET0123456789"

    private func assertNothingOfTheUploadURL(
        in text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        for secret in ["SIGSECRET0123456789", "X-Amz", "AKIDEXAMPLE", "org_1", "proj_1", "abc.jpg", "?"] {
            XCTAssertFalse(text.contains(secret), "\(what) contains \(secret): \(text)", file: file, line: line)
        }
    }

    /// The production line this pins: when the SDK gives up on an attachment it logs the last
    /// upload error, always (debug logging on or off). That error is `URLSession`'s, and
    /// `URLSession`'s errors carry the URL that failed — here the presigned upload URL, whose
    /// query string is the signature. Neither that line, nor the debug line of each failed
    /// attempt, nor the error handed to the app may carry any of it.
    func testNeitherALogLineNorTheAppsErrorCarriesThePresignedUploadURL() throws {
        let url = try XCTUnwrap(URL(string: presignedURL))
        backend.uploadURL = presignedURL
        backend.putFailure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
            NSLocalizedDescriptionKey: "The request timed out.",
            NSURLErrorFailingURLErrorKey: url,
            "NSErrorFailingURLStringKey": presignedURL,
        ])
        // Give up at the first attempt that reaches the server, so the give-up line is written.
        let sdk = makeSDK(
            outbox: FeedbackOutbox(directory: tempDirectory()), limits: .init(maxAttempts: 1, maxAge: 0)
        )
        sdk.isDebugLoggingEnabled = true
        sdk.configure(apiKey: "ck_secret_key", endpoint: endpoint)
        sdk.setUser(id: "alice-id", email: "alice@example.com")
        var outcomes: [Result<String, Error>] = []
        sdk.onFeedbackSent = { outcomes.append($0) }

        submit(sdk, "the checkout total is wrong", blobs: [screenshot()])
        waitUntil("onFeedbackSent reports the give-up") { !outcomes.isEmpty }

        XCTAssertEqual(backend.uploads.map(\.host), ["storage.example.com"], "precondition: the PUT was attempted")
        let giveUp = try XCTUnwrap(warnings.lines.first { $0.contains("giving up on attachment") }, "\(warnings.lines)")
        XCTAssertTrue(giveUp.contains("NSURLErrorDomain -1001"), "what failed is still said: \(giveUp)")
        XCTAssertTrue(debugLines.lines.contains { $0.contains("failed to upload") }, "\(debugLines.lines)")

        for line in warnings.lines + debugLines.lines {
            assertNothingOfTheUploadURL(in: line, "a log line")
            // And, as before: never the key, the user or what they wrote.
            for secret in ["ck_secret_key", "alice", "checkout total"] {
                XCTAssertFalse(line.contains(secret), "a log line contains \(secret): \(line)")
            }
        }

        guard case .failure(let error as CatchDevAttachmentsNotDelivered) = try XCTUnwrap(outcomes.first) else {
            return XCTFail("expected CatchDevAttachmentsNotDelivered, got \(outcomes)")
        }
        let underlying = try XCTUnwrap(error.underlyingError)
        assertNothingOfTheUploadURL(in: "\(underlying)", "the app's error")
        assertNothingOfTheUploadURL(in: String(reflecting: underlying), "the app's error, reflected")
        assertNothingOfTheUploadURL(in: (underlying as NSError).localizedDescription, "its description")
        guard case CatchDevError.transport(let transport) = underlying else {
            return XCTFail("expected a transport error, got \(underlying)")
        }
        XCTAssertEqual((transport as NSError).code, NSURLErrorTimedOut, "what failed is still there")
    }
}
