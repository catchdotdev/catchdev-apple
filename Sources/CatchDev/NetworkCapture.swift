import Foundation

/// Bounded store of FAILED host network calls (non-2xx responses + transport errors) for
/// the reporter's "Failed network calls" diagnostic. **Host-fed and opt-in** (matches the
/// Android SDK): the host enables it (`CatchDev.isNetworkCaptureEnabled = true`) and reports
/// failures via `CatchDev.recordFailedRequest(...)` — e.g. from a `URLSession` delegate, an
/// async wrapper, or an Alamofire/AFNetworking event monitor.
///
/// The SDK deliberately does **not** swizzle or proxy the host's `URLSession`: transparently
/// re-issuing a request loses the originating session's cookies, auth, certificate pinning,
/// and (for `uploadTask`) the request body — which would silently break the host app's
/// networking. Records are REDACTED to method + `scheme://host/path` + status; the query
/// string, headers, and body are never stored (see ``redact(_:)``). A bounded ring buffer of
/// bounded strings keeps memory constant.
final class CatchDevNetworkCapture {
    static let shared = CatchDevNetworkCapture()

    private let lock = NSLock()
    private var records: [FailedRequest] = []
    private let capacity = 20

    /// The longest method and URL kept. The host passes both in, and all twenty records travel
    /// in the report's `meta` field, which the server drops whole above 16 KB: without a bound,
    /// a few long URLs would cost the report its breadcrumbs and the app's own metadata.
    static let maxMethodLength = 16
    static let maxURLLength = 300

    private init() {}

    func record(method: String, url: String, status: Int) {
        let entry = FailedRequest(
            method: String(method.uppercased().prefix(Self.maxMethodLength)),
            url: Self.redact(url),
            status: status
        )
        lock.lock()
        records.append(entry)
        if records.count > capacity {
            records.removeFirst(records.count - capacity)
        }
        lock.unlock()
    }

    /// A snapshot of recently failed requests, oldest first.
    func snapshot() -> [FailedRequest] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    func clear() {
        lock.lock()
        records.removeAll()
        lock.unlock()
    }

    /// Keep `scheme://host/path` only — never the query string, the fragment, credentials in
    /// front of the host, headers or the body.
    ///
    /// The host app passes in whatever string it has, so this must hold for every input, not
    /// only for a well-formed absolute URL: one the parser rejects, a relative one, a bare
    /// `?token=…`. Nothing is ever returned as it came in.
    static func redact(_ url: String) -> String {
        // Never the query string or the fragment, whatever else is wrong with the string.
        var text = beforeQueryOrFragment(url)
        // Never credentials. Cut out by hand what stands in front of an `@` in the host part:
        // the parser below does not see a host in every string (`user:pw@host/path`, or one
        // it rejects outright).
        let hostStart = text.range(of: "://")?.upperBound ?? text.startIndex
        if let at = text[hostStart...].prefix(while: { $0 != "/" }).lastIndex(of: "@") {
            text.removeSubrange(hostStart...at)
        }
        var origin = ""
        var path = text // all of it, when the parser rejects the string
        if let components = URLComponents(string: text) {
            // Scheme and host only: not the port.
            if let scheme = components.scheme { origin += "\(scheme)://" }
            if let host = components.host { origin += host }
            path = components.percentEncodedPath
        }
        // Decode the path before looking at it again: a `?`, `#` or `=` can arrive
        // percent-encoded. What can't be decoded is kept only up to its first `%`.
        let decoded = path.removingPercentEncoding ?? String(path.prefix { $0 != "%" })
        let redacted = origin + redactingSecrets(in: beforeQueryOrFragment(decoded))
        return String(redacted.prefix(maxURLLength))
    }

    private static func beforeQueryOrFragment(_ text: String) -> String {
        String(text.prefix { $0 != "?" && $0 != "#" })
    }

    /// Parameter names whose value is a credential, wherever in the name the word appears
    /// (`access_token`, `apiKey`, `jsessionid`), plus every `X-Amz-…` parameter of a presigned
    /// URL. Matching more than it should only hides more.
    private static let secretNameParts = [
        "token", "key", "secret", "password", "passwd", "pwd", "signature", "sig", "auth", "session",
        "code",
    ]

    static func isSecretName<Name: StringProtocol>(_ name: Name) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix("x-amz-") || secretNameParts.contains { name.contains($0) }
    }

    /// Replace the value of every `name=value` pair in a path whose name is a secret's.
    ///
    /// The query string is already gone, but a path carries pairs of its own: matrix parameters
    /// (`/app;jsessionid=…`, which Java servers append to every URL).
    private static func redactingSecrets(in path: String) -> String {
        var out = ""
        var pair = "" // the text since the last separator
        func flush() {
            if let equals = pair.firstIndex(of: "="), isSecretName(pair[..<equals]) {
                out += pair[...equals] + "[redacted]"
            } else {
                out += pair
            }
            pair = ""
        }
        for character in path {
            if "/;&,".contains(character) {
                flush()
                out.append(character)
            } else {
                pair.append(character)
            }
        }
        flush()
        return out
    }
}
