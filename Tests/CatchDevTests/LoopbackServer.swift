import Foundation
import Network

/// A real HTTP server on `127.0.0.1`, for the few tests that have to exercise `URLSession`
/// itself rather than a stubbed `URLProtocol`: what it does with a redirect, and which headers
/// it then sends where, is decided inside the URL loading system, below anything a stub sees.
///
/// It listens on the loopback interface only, on a port the system picks, and answers every
/// request with whatever `respond` returns. Each request it receives is kept in ``requests``.
final class LoopbackServer {
    struct Request {
        let method: String
        let path: String
        /// Header names lowercased.
        let headers: [String: String]
        let body: Data
    }

    struct Response {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
    }

    private let listener: NWListener
    private let respond: (Request) -> Response
    private let lock = NSLock()
    private var received: [Request] = []
    private(set) var port: UInt16 = 0

    /// Starts listening before it returns.
    init(respond: @escaping (Request) -> Response) throws {
        self.respond = respond
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.receive(on: connection, buffer: Data())
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
        guard let port = listener.port?.rawValue, port != 0 else {
            listener.cancel()
            throw CocoaError(.featureUnsupported)
        }
        self.port = port
    }

    func stop() {
        listener.cancel()
    }

    /// The server's own address.
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    /// The same server under its other name: a different host, as far as a URL is concerned.
    var urlAsLocalhost: URL { URL(string: "http://localhost:\(port)")! }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return received
    }

    // MARK: - HTTP, just enough of it

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                self.lock.lock()
                self.received.append(request)
                self.lock.unlock()
                self.send(self.respond(request), on: connection)
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func send(_ response: Response, on connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) Status\r\n"
        for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        connection.send(
            content: Data(head.utf8) + response.body,
            completion: .contentProcessed { _ in connection.cancel() }
        )
    }

    /// A whole request, or `nil` while part of it is still to come.
    private static func parse(_ buffer: Data) -> Request? {
        guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        let body = buffer[headEnd.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(
            method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body)
        )
    }
}
