import XCTest
@testable import CatchDev

/// The rules every request the SDK makes is held to: `https` only (plain `http` to this device
/// alone), no redirects, bounded time, nothing shared with the host app's own session, and no
/// request URL left inside an error.
///
/// The redirect tests run against real loopback servers through the SDK's real session
/// (`FeedbackClient()` / `AttachmentUploader()` with no session injected). Whether a redirect is
/// followed, and which headers travel with it, is decided inside the URL loading system; a
/// stubbed `URLProtocol` would only show what the stub was written to do.
final class TransportTests: XCTestCase {
    private let key = "ck_must_not_leak"
    private var servers: [LoopbackServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        MockURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func server(
        _ respond: @escaping (LoopbackServer.Request) -> LoopbackServer.Response
    ) throws -> LoopbackServer {
        let server = try LoopbackServer(respond: respond)
        servers.append(server)
        return server
    }

    /// A server that answers every request with a redirect to the same path on `target`.
    private func redirector(_ status: Int, to target: URL) throws -> LoopbackServer {
        try server { request in
            LoopbackServer.Response(status: status, headers: ["Location": target.absoluteString + request.path])
        }
    }

    /// Somewhere a redirect points to. It answers like the real thing would, so a followed
    /// redirect would look like a success to the SDK.
    private func elsewhere() throws -> LoopbackServer {
        try server { _ in
            LoopbackServer.Response(
                status: 200,
                body: Data(#"{"id":"fb_elsewhere","uploadUrl":"http://127.0.0.1:1/x","key":"k"}"#.utf8)
            )
        }
    }

    private func configuration(_ endpoint: URL) -> Configuration {
        Configuration(apiKey: key, endpoint: endpoint)
    }

    /// Run one asynchronous call to its result.
    private func outcome<Value>(
        _ description: String, _ start: (@escaping (Result<Value, Error>) -> Void) -> Void
    ) throws -> Result<Value, Error> {
        var result: Result<Value, Error>?
        let done = expectation(description: description)
        start { result = $0; done.fulfill() }
        wait(for: [done], timeout: 10)
        return try XCTUnwrap(result)
    }

    /// A session over `MockURLProtocol` that counts the requests reaching the network layer.
    private func countingSession(_ counter: AttemptCounter, status: Int = 200, body: String = "{}") -> URLSession {
        MockURLProtocol.handler = { request in
            _ = counter.increment()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(body.utf8))
        }
        return URLSession(configuration: MockURLProtocol.sessionConfiguration())
    }

    private func assertInsecure<Value>(
        _ result: Result<Value, Error>, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .failure(CatchDevError.transport(let error)) = result, error is InsecureURLError else {
            return XCTFail("\(message): expected the request to be refused, got \(result)", file: file, line: line)
        }
    }

    // MARK: - https only

    func testOnlyHTTPSIsAllowedExceptToThisDevice() throws {
        let allowed = [
            "https://api.catch.dev",
            "HTTPS://API.CATCH.DEV/base",
            "https://203.0.113.7:8443",
            "http://localhost:4000",
            "http://LOCALHOST",
            "http://127.0.0.1:53124/upload/feedback/uploads/a.bin",
            "http://[::1]:4000",
        ]
        for string in allowed {
            XCTAssertTrue(TransportSecurity.allows(try XCTUnwrap(URL(string: string))), string)
        }

        let refused = [
            "http://api.catch.dev", // the plain mistake
            "http://192.168.1.20:4000", // another machine on the network is not this device
            "http://10.0.2.2:4000",
            "http://127.0.0.2",
            "http://localhost.example.com", // names that only look local
            "http://127.0.0.1.example.com",
            "http://localhost@example.com/",
            "http://example.com/localhost",
            "ws://localhost:4000", // not http at all
            "ftp://localhost",
            "file:///etc/hosts",
            "api.catch.dev", // no scheme
            "/api/v1/feedback/report",
            "https:///no-host",
        ]
        for string in refused {
            XCTAssertFalse(TransportSecurity.allows(try XCTUnwrap(URL(string: string))), string)
        }
    }

    /// The report POST carries the access key. To a plain-http endpoint it is refused before
    /// any request is made, whatever built the configuration.
    func testAReportIsNotSentToAPlainHTTPEndpoint() throws {
        let requests = AttemptCounter()
        let client = FeedbackClient(session: countingSession(requests), boundaryProvider: { "B" })

        let result = try outcome("send") {
            client.send(
                FeedbackReport(message: "x"),
                configuration: self.configuration(URL(string: "http://api.example.com")!),
                completion: $0
            )
        }

        assertInsecure(result, "http endpoint")
        XCTAssertEqual(requests.count, 0, "nothing may leave the device: the key would travel in the clear")
    }

    func testAnUploadURLIsNotMintedFromAPlainHTTPEndpoint() throws {
        let requests = AttemptCounter()
        let uploader = AttachmentUploader(session: countingSession(requests))

        let result = try outcome("mint") {
            uploader.requestUploadURL(
                kind: .screenshot, contentType: "image/jpeg", size: 4, filename: nil,
                configuration: self.configuration(URL(string: "http://api.example.com")!),
                completion: $0
            )
        }

        assertInsecure(result, "http endpoint")
        XCTAssertEqual(requests.count, 0)
    }

    /// The upload URL is whatever the mint answered. The user's screenshot goes out over https,
    /// or not at all.
    func testAttachmentBytesAreNotPutToAPlainHTTPUploadURL() throws {
        let puts = AttemptCounter()
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if request.url?.path.hasSuffix("/feedback/upload-url") == true {
                let json = #"{"uploadUrl":"http://storage.example.com/put/abc?X-Amz-Signature=s","key":"feedback/uploads/abc.jpg"}"#
                return (response, Data(json.utf8))
            }
            _ = puts.increment()
            return (response, Data())
        }
        let uploader = AttachmentUploader(session: URLSession(configuration: MockURLProtocol.sessionConfiguration()))

        let result = try outcome("upload") {
            uploader.upload(
                data: Data([1, 2, 3]), kind: .screenshot, contentType: "image/jpeg", filename: nil,
                annotated: false, configuration: self.configuration(URL(string: "https://api.example.com")!),
                completion: $0
            )
        }

        assertInsecure(result, "http upload URL")
        XCTAssertEqual(puts.count, 0, "the bytes must not be sent")
    }

    /// Plain http stays usable for a backend on the developer's own machine, uploads included.
    /// (The redirect tests below rely on it too: their servers are on 127.0.0.1.)
    func testPlainHTTPToThisDeviceStillWorksEndToEnd() throws {
        var api: LoopbackServer!
        api = try server { request in
            if request.path.hasSuffix("/feedback/upload-url") {
                let json = #"{"uploadUrl":"\#(api.url.absoluteString)/put/abc","key":"feedback/uploads/abc.jpg"}"#
                return LoopbackServer.Response(status: 200, body: Data(json.utf8))
            }
            return LoopbackServer.Response(status: 200, body: Data(#"{"id":"fb_local"}"#.utf8))
        }

        // The SDK's own session: no session is injected. (Held in a local because `upload`
        // captures its uploader weakly.)
        let uploader = AttachmentUploader()
        let uploaded = try outcome("upload") {
            uploader.upload(
                data: Data([1, 2, 3, 4]), kind: .screenshot, contentType: "image/jpeg", filename: nil,
                annotated: false, configuration: self.configuration(api.url), completion: $0
            )
        }
        XCTAssertEqual(try uploaded.get().key, "feedback/uploads/abc.jpg")
        let sent = try outcome("send") {
            FeedbackClient().send(FeedbackReport(message: "x"), configuration: self.configuration(api.url), completion: $0)
        }
        XCTAssertEqual(try sent.get().id, "fb_local")

        XCTAssertEqual(api.requests.map(\.method), ["POST", "PUT", "POST"])
        XCTAssertEqual(api.requests[1].body, Data([1, 2, 3, 4]), "the bytes arrived")
        XCTAssertNil(api.requests[1].headers["x-access-token"], "the key is never sent to the upload URL")
    }

    // MARK: - No redirects

    /// The production failure this pins: `URLSession` follows a redirect by default and repeats
    /// the request at the new address, `x-access-token` included. Whatever status the redirect
    /// has, the SDK must stop at it, report it as a failed request, and send nothing to the
    /// address it named.
    func testARedirectedReportPOSTIsNotFollowedSoTheKeyNeverReachesAnotherHost() throws {
        for status in [301, 302, 303, 307, 308] {
            let other = try elsewhere()
            let api = try redirector(status, to: other.urlAsLocalhost)

            let result = try outcome("send \(status)") {
                FeedbackClient().send(
                    FeedbackReport(message: "x"), configuration: self.configuration(api.url), completion: $0
                )
            }

            guard case .failure(CatchDevError.server(let answered)) = result else {
                XCTFail("a \(status) must fail the send, got \(result)")
                continue
            }
            XCTAssertEqual(answered, status, "the redirect itself is the answer")
            XCTAssertEqual(api.requests.first?.headers["x-access-token"], key, "sanity: the endpoint got the key")
            XCTAssertEqual(api.requests.count, 1)
            XCTAssertTrue(
                other.requests.isEmpty,
                "a \(status) was followed: \(other.requests.count) request(s) reached the other host, "
                    + "x-access-token = \(other.requests.first?.headers["x-access-token"] ?? "none")"
            )
        }
    }

    func testARedirectedUploadURLRequestIsNotFollowed() throws {
        let other = try elsewhere()
        let api = try redirector(307, to: other.urlAsLocalhost)

        let result = try outcome("mint") {
            AttachmentUploader().requestUploadURL(
                kind: .screenshot, contentType: "image/jpeg", size: 4, filename: nil,
                configuration: self.configuration(api.url), completion: $0
            )
        }

        guard case .failure(CatchDevError.server(let status)) = result else {
            return XCTFail("a redirected mint must fail, got \(result)")
        }
        XCTAssertEqual(status, 307)
        XCTAssertEqual(api.requests.count, 1)
        XCTAssertTrue(other.requests.isEmpty, "the key must not follow the redirect")
    }

    /// A redirected PUT would hand the user's screenshot or recording to the host it named.
    func testARedirectedAttachmentUploadIsNotFollowedSoTheBytesStayHome() throws {
        for status in [302, 307, 308] {
            let other = try elsewhere()
            let storage = try redirector(status, to: other.urlAsLocalhost)

            let result = try outcome("put \(status)") {
                AttachmentUploader().put(
                    Data("the user's screenshot".utf8),
                    to: storage.url.appendingPathComponent("put/abc"), contentType: "image/jpeg", completion: $0
                )
            }

            guard case .failure(CatchDevError.server(let answered)) = result else {
                XCTFail("a \(status) must fail the upload, got \(result)")
                continue
            }
            XCTAssertEqual(answered, status)
            XCTAssertEqual(storage.requests.count, 1)
            XCTAssertTrue(other.requests.isEmpty, "the attachment's bytes must not follow the redirect")
        }
    }

    // MARK: - The session

    func testTheSDKUsesItsOwnSessionWithTimeoutsAndNoCookies() {
        XCTAssertFalse(Transport.session === URLSession.shared)
        XCTAssertTrue(Transport.session.delegate is RedirectRefusal)

        let configuration = Transport.session.configuration
        XCTAssertEqual(configuration.timeoutIntervalForRequest, Transport.idleTimeout)
        XCTAssertEqual(configuration.timeoutIntervalForResource, Transport.requestTimeout)
        XCTAssertLessThanOrEqual(Transport.idleTimeout, 60, "a stalled request must fail within a minute")
        XCTAssertLessThanOrEqual(
            Transport.requestTimeout, 60 * 60,
            "no request may run for hours (URLSession's own default is seven days)"
        )
        XCTAssertNil(configuration.httpCookieStorage, "the host app's cookies are not the SDK's to send")
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCache)
    }

    // MARK: - No request URL in an error

    private let presignedURL = URL(
        string: "https://storage.example.com/bucket/org_1/proj_1/feedback/uploads/abc.jpg"
            + "?X-Amz-Credential=AKIDEXAMPLE&X-Amz-Signature=SIGSECRET0123456789"
    )!

    /// The error a failed `URLSession` request really carries: the whole URL, twice, and again
    /// inside the underlying error.
    private func uploadError(for url: URL) -> NSError {
        let underlying = NSError(
            domain: kCFErrorDomainCFNetwork as String, code: -1001,
            userInfo: [NSURLErrorFailingURLErrorKey: url, "NSErrorFailingURLStringKey": url.absoluteString]
        )
        return NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: [
            NSLocalizedDescriptionKey: "The request timed out.",
            NSURLErrorFailingURLErrorKey: url,
            "NSErrorFailingURLStringKey": url.absoluteString,
            NSUnderlyingErrorKey: underlying,
        ])
    }

    private func assertNoPresignedURL(_ text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in ["SIGSECRET0123456789", "X-Amz", "AKIDEXAMPLE", "org_1", "proj_1", "abc.jpg"] {
            XCTAssertFalse(text.contains(secret), "\(what) contains \(secret): \(text)", file: file, line: line)
        }
    }

    func testWithoutRequestURLKeepsWhatFailedAndDropsWhere() {
        let scrubbed = Transport.withoutRequestURL(uploadError(for: presignedURL)) as NSError

        XCTAssertEqual(scrubbed.domain, NSURLErrorDomain)
        XCTAssertEqual(scrubbed.code, NSURLErrorTimedOut)
        XCTAssertEqual(scrubbed.localizedDescription, "The request timed out.")
        XCTAssertEqual((scrubbed as? URLError)?.code, .timedOut, "still a URLError to a host app that asks")
        XCTAssertEqual(
            (scrubbed.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString,
            "https://storage.example.com", "only where it was going, not which object or with what signature"
        )
        assertNoPresignedURL("\(scrubbed)", "the error")
        assertNoPresignedURL(String(reflecting: scrubbed), "the error's debug description")
        assertNoPresignedURL("\(scrubbed.userInfo)", "the error's userInfo")
    }

    /// End to end through the uploader: the error a failed PUT hands back, which travels on to
    /// `CatchDevAttachmentsNotDelivered.underlyingError` and into the host app's own logs.
    func testAFailedUploadsErrorDoesNotCarryThePresignedURL() throws {
        let failure = uploadError(for: presignedURL)
        MockURLProtocol.handler = { _ in throw failure }
        let uploader = AttachmentUploader(session: URLSession(configuration: MockURLProtocol.sessionConfiguration()))

        let result = try outcome("put") {
            uploader.put(Data([1]), to: self.presignedURL, contentType: "image/jpeg", completion: $0)
        }

        guard case .failure(let error) = result, case CatchDevError.transport(let underlying) = error else {
            return XCTFail("expected a transport failure, got \(result)")
        }
        XCTAssertEqual((underlying as NSError).code, NSURLErrorTimedOut)
        assertNoPresignedURL("\(error)", "the upload's error")
        assertNoPresignedURL(String(reflecting: error), "the upload's error, reflected")
        assertNoPresignedURL("\((underlying as NSError).userInfo)", "its userInfo")
    }

    // MARK: - Errors in log lines

    func testAnErrorIsLoggedAsItsKindAndCodeNeverItsDescription() {
        let logged = CatchDev.logDescription(of: CatchDevError.transport(uploadError(for: presignedURL)))
        XCTAssertEqual(logged, "NSURLErrorDomain -1001 (storage.example.com)")
        assertNoPresignedURL(logged, "the log text")

        XCTAssertEqual(CatchDev.logDescription(of: CatchDevError.server(status: 403)), "HTTP 403")
        XCTAssertEqual(CatchDev.logDescription(of: CatchDevError.notStarted), "not started")
        XCTAssertEqual(
            CatchDev.logDescription(of: CatchDevError.transport(OutboxError.blobMissing)), "blobMissing"
        )
        XCTAssertEqual(
            CatchDev.logDescription(of: CatchDevError.transport(InsecureURLError())), "refused: not an https URL"
        )

        // A file error names a path inside the app's container: logged without it too.
        let fileError = CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: "/var/mobile/Containers/Data/x"])
        XCTAssertEqual(CatchDev.logDescription(of: fileError), "NSCocoaErrorDomain 640")
    }
}
