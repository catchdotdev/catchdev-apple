import XCTest
@testable import CatchDev

/// A stubbed catch.dev + storage backend for `MockURLProtocol` that records WHERE each request
/// went and WITH WHICH KEY: the host, the path and the `x-access-token` header. For the tests
/// about a report reaching the right tenant, or not being sent at all.
///
/// It routes the three hops the SDK makes: the upload-URL mint, the PUT to storage, and the
/// report POST (answered with `attachments: <listed count>`, so a delivery completes).
final class RecordingBackend {
    struct Hit: Equatable {
        let method: String
        let host: String
        let path: String
        /// The `x-access-token` header, if the request carried one.
        let key: String?
        /// The request body as text (the multipart report; empty for an upload).
        var body = ""
    }

    private let lock = NSLock()
    private var _hits: [Hit] = []
    private var _offline = false
    private var _putFailure: Error?
    private var _uploadURL = "https://storage.example.com/put/1"
    private var _onPut: (() -> Void)?
    private var _tooManyRequests: TooManyRequestsAnswer?

    /// A 429 the backend answers with, as its rate limiter does.
    struct TooManyRequestsAnswer {
        /// The requests it applies to: those whose path ends with this.
        let path: String
        /// The `retry-after` header; `nil` sends none.
        let retryAfter: String?
    }

    /// Every request that reached the network layer, in order.
    var hits: [Hit] { lock.lock(); defer { lock.unlock() }; return _hits }
    /// Just the report POSTs.
    var reports: [Hit] { hits.filter { $0.path.hasSuffix("/feedback/report") } }
    /// Just the PUTs to storage.
    var uploads: [Hit] { hits.filter { $0.method == "PUT" } }

    /// Every request fails as it does with no network (and is not recorded: nothing arrived).
    var offline: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _offline }
        set { lock.lock(); defer { lock.unlock() }; _offline = newValue }
    }

    /// Fail every PUT to storage with this error, as `URLSession` reports a transport failure.
    var putFailure: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _putFailure }
        set { lock.lock(); defer { lock.unlock() }; _putFailure = newValue }
    }

    /// The presigned URL the mint hands out.
    var uploadURL: String {
        get { lock.lock(); defer { lock.unlock() }; return _uploadURL }
        set { lock.lock(); defer { lock.unlock() }; _uploadURL = newValue }
    }

    /// Run once, from inside the first PUT: while an upload is genuinely in flight.
    var onPut: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onPut }
        set { lock.lock(); defer { lock.unlock() }; _onPut = newValue }
    }

    /// While set, the requests it names are answered 429 Too Many Requests. They are recorded:
    /// they reached the server.
    var tooManyRequests: TooManyRequestsAnswer? {
        get { lock.lock(); defer { lock.unlock() }; return _tooManyRequests }
        set { lock.lock(); defer { lock.unlock() }; _tooManyRequests = newValue }
    }

    func install() {
        MockURLProtocol.handler = { [self] request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if method == "PUT", let hook = claimPutHook() { hook() } // outside the lock: it re-enters the SDK

            lock.lock()
            defer { lock.unlock() }
            if _offline { throw URLError(.notConnectedToInternet) }
            _hits.append(Hit(
                method: method, host: request.url?.host ?? "", path: path,
                key: request.value(forHTTPHeaderField: "x-access-token"),
                body: method == "PUT" ? "" : Self.bodyString(request)
            ))

            func ok(_ json: String) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            if let refusal = _tooManyRequests, path.hasSuffix(refusal.path) {
                let headers = refusal.retryAfter.map { ["Retry-After": $0] }
                let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: headers)!
                return (response, Data("{\"message\":\"Too many requests\"}".utf8))
            }
            if path.hasSuffix("/feedback/upload-url") {
                return ok("{\"uploadUrl\":\"\(_uploadURL)\",\"key\":\"feedback/uploads/\(_hits.count).bin\"}")
            }
            if path.hasSuffix("/feedback/report") {
                let listed = Self.listedAttachments(in: _hits[_hits.count - 1].body)
                return ok("{\"id\":\"fb_server\",\"attachments\":\(listed)}")
            }
            if let failure = _putFailure { throw failure }
            return ok("")
        }
    }

    private func claimPutHook() -> (() -> Void)? {
        lock.lock(); defer { lock.unlock() }
        let hook = _onPut
        _onPut = nil
        return hook
    }

    /// How many attachment references a report body lists.
    private static func listedAttachments(in body: String) -> Int {
        guard
            let start = body.range(of: "name=\"attachments\"\r\n\r\n"),
            let end = body[start.upperBound...].range(of: "\r\n"),
            let list = try? JSONSerialization.jsonObject(
                with: Data(body[start.upperBound..<end.lowerBound].utf8)
            ) as? [Any]
        else { return 0 }
        return list.count
    }

    /// URLSession often moves `httpBody` into a stream by the time a `URLProtocol` sees it.
    private static func bodyString(_ request: URLRequest) -> String {
        if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open(); defer { stream.close() }
        var data = Data()
        let size = 8192
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: size)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Lines an SDK logged, from whichever thread logged them.
final class LineLog {
    private let lock = NSLock()
    private var _lines: [String] = []

    var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }

    func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        _lines.append(line)
    }
}

/// A clock a test moves forward by hand. Read from the SDK's outbox queue, so locked.
final class ManualClock {
    private let lock = NSLock()
    private var current = Date()

    var now: Date { lock.lock(); defer { lock.unlock() }; return current }

    func advance(days: Double) {
        advance(seconds: days * 24 * 60 * 60)
    }

    /// Back in time when negative, as when someone sets the device's clock back.
    func advance(seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }
}

/// What the tests that drive a whole `CatchDev` over a `RecordingBackend` share.
class RecordingBackendTestCase: XCTestCase {
    private(set) var backend: RecordingBackend!
    let warnings = LineLog()
    let debugLines = LineLog()
    private var tempDirs: [URL] = []

    override func setUp() {
        super.setUp()
        backend = RecordingBackend()
        backend.install()
    }

    override func tearDown() {
        MockURLProtocol.handler = nil
        backend = nil
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        tempDirs = []
        super.tearDown()
    }

    /// A throwaway outbox directory, removed after the test.
    func tempDirectory() -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("catchdev-\(UUID().uuidString)", isDirectory: true)
        tempDirs.append(dir)
        return dir
    }

    /// An SDK over the recording backend, NOT started: each test starts it with the key and
    /// endpoint it is about. Its warnings and (once switched on) debug lines are captured.
    func makeSDK(
        outbox: FeedbackOutbox?,
        limits: CatchDev.AttachmentRetryLimits = .standard,
        clock: ManualClock? = nil
    ) -> CatchDev {
        let session = URLSession(configuration: MockURLProtocol.sessionConfiguration())
        let (warnings, debugLines) = (self.warnings, self.debugLines)
        return CatchDev(
            client: FeedbackClient(session: session, boundaryProvider: { "B" }),
            uploader: AttachmentUploader(session: session),
            outbox: outbox,
            attachmentRetryLimits: limits,
            attachmentRetryBackoff: CatchDev.AttachmentRetryBackoff(initialDelay: 0, maxDelay: 0),
            now: { clock?.now ?? Date() },
            warningLog: { warnings.append($0) },
            debugLog: { debugLines.append($0) }
        )
    }

    func screenshot(_ bytes: Int = 64) -> PendingBlob {
        PendingBlob(
            kind: .screenshot, data: Data(repeating: 0xEE, count: bytes),
            contentType: "image/jpeg", filename: "screenshot.jpg", annotated: false
        )
    }

    /// Submit and wait for the reporter's view of the send.
    @discardableResult
    func submit(
        _ sdk: CatchDev, _ message: String, blobs: [PendingBlob] = [], traceId: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Result<CatchDev.SubmissionOutcome, Error> {
        var outcome: Result<CatchDev.SubmissionOutcome, Error>?
        let done = expectation(description: "submit \(message)")
        sdk.submit(message: message, imageData: nil, pendingAttachments: blobs, traceId: traceId) { result in
            outcome = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return outcome ?? .failure(CatchDevError.notStarted)
    }

    /// Spin the main run loop until `condition` holds.
    func waitUntil(
        _ description: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out waiting until \(description)", file: file, line: line)
    }

    /// Wait for the flush that `start` (or `flushPending`) kicked off to be over, then let
    /// anything it should NOT have done show up before the test asserts it didn't.
    func waitForFlush(_ sdk: CatchDev, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("the flush finishes", file: file, line: line) { !sdk.isFlushInProgress }
        let settled = expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { settled.fulfill() }
        wait(for: [settled], timeout: 2)
    }
}
