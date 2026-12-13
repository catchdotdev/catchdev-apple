import Foundation
import Network

/// A tiny in-process HTTP server used by the UI tests so `CatchDev` submissions succeed
/// deterministically without a real backend. The example app starts it under the
/// `-CatchDevUITest` launch argument and points `CatchDev` at `http://127.0.0.1:<port>`.
///
/// It routes the requests the SDK makes. The "Shake to Report" hint's config:
///   • `GET  /api/v1/feedback/config`     → 404, as a server without the route, unless the
///     launch names an answer (``hintAnswer``). So the hint shows in the tests that ask for it,
///     and in no other.
/// The three of the reporter:
///   • `POST /api/v1/feedback/upload-url` → mint a (loopback) presigned URL + key
///   • `PUT  /upload/...`                 → accept the attachment bytes (200)
///   • `POST /api/v1/feedback/report`     → parse the multipart and reply `{ id }`
/// then surfaces the parsed report to the debug probe so the UI tests can assert exactly
/// what the SDK sent (type, severity, area, contact, attachment count, breadcrumbs, …).
/// `GET /latest-upload` gives a UI test the bytes of the latest attachment, such as the
/// screenshot, as they were uploaded.
///
/// A test can make it misbehave the way a real server can't be made to on demand:
/// ``reportStatus`` refuses reports, ``holdsReport`` keeps a report waiting for its answer.
final class MockFeedbackServer {
    struct ReceivedRequest {
        let screenName: String?
        let breadcrumbs: [String]
        let message: String?
        let type: String?
        let severity: String?
        let area: String?
        let email: String?
        let attachmentCount: Int
        let sessionId: String?
    }

    static let shared = MockFeedbackServer()

    /// Invoked (on a background queue) once a full `/feedback/report` has been parsed.
    var onRequestReceived: ((ReceivedRequest) -> Void)?

    /// Invoked (on a background queue) for EVERY request, for test diagnostics.
    var onAnyRequest: ((_ method: String, _ path: String) -> Void)?

    /// The status every `/feedback/report` is answered with (`-CatchDevMockReportStatus 503`).
    /// Uploads are still accepted, as when storage is up and the API is not.
    var reportStatus = 200

    /// How many reports get ``reportStatus`` before the server takes them again
    /// (`-CatchDevMockRefusals 1`): an outage that ends. `nil` refuses every report.
    var refusalsLeft: Int?

    /// Keep the answer to a report back until the reporter is no longer on screen
    /// (`-CatchDevMockHoldsReport`), so a test that leaves the reporter while it is sending
    /// knows the report was still unanswered when it left.
    var holdsReport = false

    /// How `GET /api/v1/feedback/config` is answered (`-CatchDevMockHint <answer>`).
    enum HintAnswer: String {
        /// The hint is on, with the SDK's own look.
        case enabled
        /// The hint is on, in colours nothing else on screen has: magenta under green words.
        case styled
        /// The team turned the hint off in the dashboard.
        case disabled
        /// The server fails: 500.
        case fail
    }

    /// `nil`: 404.
    var hintAnswer: HintAnswer?

    /// How many times the config was asked for. Kept here, not counted by the debug probe: the
    /// SDK asks as it starts, before the app has a window to put a probe in.
    var hintConfigRequests: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return _hintConfigRequests
    }
    private var _hintConfigRequests = 0
    private let countLock = NSLock()

    /// The longest a held report waits. Under the SDK's own 60 s request timeout.
    private static let longestHold: TimeInterval = 40

    private let state = NSCondition()
    private var hostScreenIsVisible = true
    /// The bytes of the latest attachment upload, as storage would keep them. A UI test reads them
    /// back with `GET /latest-upload`.
    private var latestUpload: Data?

    private var listener: NWListener?
    private(set) var port: UInt16 = 0

    /// Read the launch arguments that change how the server answers.
    func configureFromLaunchArguments() {
        let arguments = ProcessInfo.processInfo.arguments
        func number(after flag: String) -> Int? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return Int(arguments[index + 1])
        }
        reportStatus = number(after: "-CatchDevMockReportStatus") ?? 200
        refusalsLeft = number(after: "-CatchDevMockRefusals")
        holdsReport = LaunchSwitch.mockHoldsReport.isOn
        if let index = arguments.firstIndex(of: "-CatchDevMockHint"), arguments.indices.contains(index + 1) {
            hintAnswer = HintAnswer(rawValue: arguments[index + 1])
        }
    }

    /// One of the app's own screens is on screen, or (`false`) the reporter has covered it.
    func hostScreen(isVisible: Bool) {
        state.lock()
        hostScreenIsVisible = isVisible
        state.broadcast()
        state.unlock()
    }

    @discardableResult
    func start() -> UInt16 {
        guard listener == nil else { return port }
        do {
            // On 127.0.0.1 only. A simulator shares the Mac's ports, and another program's server on
            // 127.0.0.1 can take the port of one that listens on every address, and its requests.
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .global())
                self?.receive(on: connection, buffer: Data())
                // Safety net: URLSession opens speculative loopback connections that send
                // no data; left open, the receive on them never completes and they pile up
                // across many sends until the listener stops servicing real requests (a
                // hang with no error). Force-close every connection after a few seconds —
                // far longer than any real request needs, and longer than a held report waits.
                let longest = (self?.holdsReport ?? false) ? Self.longestHold + 6 : 6
                DispatchQueue.global().asyncAfter(deadline: .now() + longest) { connection.cancel() }
            }
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    self?.port = listener.port?.rawValue ?? 0
                    ready.signal()
                }
            }
            listener.start(queue: .global())
            self.listener = listener
            _ = ready.wait(timeout: .now() + 5)
            return port
        } catch {
            return 0
        }
    }

    // MARK: - Receiving

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            var buffer = buffer
            if let data = data, !data.isEmpty { buffer.append(data) }

            if self.isBodyComplete(buffer) || isComplete || error != nil {
                self.respond(on: connection, to: buffer)
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(on connection: NWConnection, to buffer: Data) {
        let (method, path) = Self.requestLine(buffer)
        if method == "GET", path == "/api/v1/feedback/config" {
            countLock.lock()
            _hintConfigRequests += 1
            countLock.unlock()
        }
        onAnyRequest?(method, path)
        if method == "GET", path == "/api/v1/feedback/config" {
            answerHintConfig(on: connection)
        } else if path.contains("feedback/upload-url") {
            let key = "feedback/uploads/uitest-\(UUID().uuidString).bin"
            let url = "http://127.0.0.1:\(port)/upload/\(key)"
            send(json: "{\"uploadUrl\":\"\(url)\",\"key\":\"\(key)\",\"expiresIn\":600}", on: connection)
        } else if method == "PUT" {
            if let headers = buffer.range(of: Data("\r\n\r\n".utf8)) {
                state.lock()
                latestUpload = buffer.subdata(in: headers.upperBound..<buffer.endIndex)
                state.unlock()
            }
            send(json: "{\"ok\":true}", on: connection)
        } else if method == "GET", path == "/latest-upload" {
            state.lock()
            let upload = latestUpload ?? Data()
            state.unlock()
            send(upload, on: connection)
        } else if path.contains("feedback/report") {
            handle(request: buffer)
            answerReport(on: connection)
        } else {
            send(json: "{\"id\":\"uitest-123\"}", on: connection)
        }
    }

    private func answerHintConfig(on connection: NWConnection) {
        switch hintAnswer {
        case .enabled?:
            send(json: "{\"shakeHint\":{\"enabled\":true,\"cornerRadius\":14,\"backgroundColor\":null,\"textColor\":null}}", on: connection)
        case .styled?:
            send(
                json: "{\"shakeHint\":{\"enabled\":true,\"cornerRadius\":4,\"backgroundColor\":\"#FF00FF\",\"textColor\":\"#00FF00\"}}",
                on: connection
            )
        case .disabled?:
            send(json: "{\"shakeHint\":{\"enabled\":false,\"cornerRadius\":14,\"backgroundColor\":null,\"textColor\":null}}", on: connection)
        case .fail?:
            send(json: "{\"message\":\"the mock server fails\"}", status: 500, on: connection)
        case nil:
            send(json: "{\"message\":\"Not found\"}", status: 404, on: connection)
        }
    }

    private func answerReport(on connection: NWConnection) {
        if holdsReport { waitUntilTheReporterIsLeft() }
        if refusesThisReport() {
            send(json: "{\"message\":\"refused by the mock server\"}", status: reportStatus, on: connection)
        } else {
            send(json: "{\"id\":\"uitest-123\"}", on: connection)
        }
    }

    private func refusesThisReport() -> Bool {
        state.lock()
        defer { state.unlock() }
        guard reportStatus != 200 else { return false }
        guard let left = refusalsLeft else { return true }
        refusalsLeft = max(0, left - 1)
        return left > 0
    }

    /// Blocks this request's queue (a global one) until a screen of the app is back on top.
    private func waitUntilTheReporterIsLeft() {
        let deadline = Date().addingTimeInterval(Self.longestHold)
        state.lock()
        while !hostScreenIsVisible, state.wait(until: deadline) {}
        state.unlock()
    }

    private func send(_ body: Data, on connection: NWConnection) {
        let head = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: application/octet-stream\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(
            content: Data(head.utf8) + body,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    private func send(json body: String, status: Int = 200, on connection: NWConnection) {
        let response = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
            + body
        connection.send(
            content: Data(response.utf8),
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    // MARK: - Parsing

    private func isBodyComplete(_ buffer: Data) -> Bool {
        guard let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)) else { return false }
        guard let length = headerLine(named: "content-length", in: buffer).flatMap({ Int($0) }) else {
            // No body (e.g. a bodiless GET) — headers alone complete the request.
            return true
        }
        let bodyCount = buffer.distance(from: headerRange.upperBound, to: buffer.endIndex)
        return bodyCount >= length
    }

    private func handle(request buffer: Data) {
        guard let onRequestReceived = onRequestReceived else { return }
        guard
            let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)),
            let boundary = boundary(in: buffer)
        else { return }
        let body = buffer.subdata(in: headerRange.upperBound..<buffer.endIndex)
        let fields = parseFields(body: body, boundary: boundary)
        func str(_ key: String) -> String? { fields[key].flatMap { String(data: $0, encoding: .utf8) } }

        let metaString = str("meta")
        onRequestReceived(ReceivedRequest(
            screenName: str("screenName"),
            breadcrumbs: metaString.map(Self.breadcrumbs(fromMeta:)) ?? [],
            message: str("message"),
            type: str("type"),
            severity: str("severity"),
            area: str("area"),
            email: str("email"),
            attachmentCount: str("attachments").flatMap(Self.attachmentCount(fromJSON:)) ?? 0,
            sessionId: metaString.flatMap(Self.sessionId(fromMeta:))
        ))
    }

    private func parseFields(body: Data, boundary: String) -> [String: Data] {
        var fields: [String: Data] = [:]
        let delimiter = Data("--\(boundary)".utf8)
        let headerSep = Data("\r\n\r\n".utf8)

        var positions: [Data.Index] = []
        var searchStart = body.startIndex
        while let range = body.range(of: delimiter, options: [], in: searchStart..<body.endIndex) {
            positions.append(range.lowerBound)
            searchStart = range.upperBound
        }
        guard positions.count >= 2 else { return fields }

        for i in 0..<(positions.count - 1) {
            let partStart = body.index(positions[i], offsetBy: delimiter.count)
            let partEnd = positions[i + 1]
            guard partStart < partEnd else { continue }
            let part = body.subdata(in: partStart..<partEnd)
            guard let sep = part.range(of: headerSep) else { continue }
            let headerData = part.subdata(in: part.startIndex..<sep.lowerBound)
            var content = part.subdata(in: sep.upperBound..<part.endIndex)
            if content.count >= 2 {
                content = content.subdata(in: content.startIndex..<content.index(content.endIndex, offsetBy: -2))
            }
            guard
                let headers = String(data: headerData, encoding: .utf8),
                let name = Self.name(inDisposition: headers)
            else { continue }
            fields[name] = content
        }
        return fields
    }

    private func headerLine(named name: String, in buffer: Data) -> String? {
        guard
            let headerRange = buffer.range(of: Data("\r\n\r\n".utf8)),
            let headers = String(
                data: buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound),
                encoding: .utf8
            )
        else { return nil }
        for line in headers.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if parts.count == 2, parts[0].lowercased() == name { return parts[1] }
        }
        return nil
    }

    private func boundary(in buffer: Data) -> String? {
        guard
            let contentType = headerLine(named: "content-type", in: buffer),
            let range = contentType.range(of: "boundary=")
        else { return nil }
        return String(contentType[range.upperBound...])
    }

    private static func requestLine(_ buffer: Data) -> (method: String, path: String) {
        guard
            let lineEnd = buffer.range(of: Data("\r\n".utf8)),
            let line = String(data: buffer.subdata(in: buffer.startIndex..<lineEnd.lowerBound), encoding: .utf8)
        else { return ("", "") }
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return ("", "") }
        return (String(parts[0]), String(parts[1]))
    }

    private static func name(inDisposition headers: String) -> String? {
        guard let range = headers.range(of: "name=\"") else { return nil }
        let rest = headers[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private static func breadcrumbs(fromMeta meta: String) -> [String] {
        guard
            let data = meta.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let crumbs = object["catchdev.breadcrumbs"] as? [[String: Any]]
        else { return [] }
        return crumbs.compactMap { $0["screen"] as? String }
    }

    private static func sessionId(fromMeta meta: String) -> String? {
        guard
            let data = meta.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["catchdev.sessionId"] as? String
    }

    private static func attachmentCount(fromJSON json: String) -> Int? {
        guard
            let data = json.data(using: .utf8),
            let array = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return nil }
        return array.count
    }
}
