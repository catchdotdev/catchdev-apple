import Foundation

/// Which URLs the SDK will send to.
///
/// Every request carries something that must not travel in the clear: the access key (the API
/// calls) or the user's screenshot, recording or file (the uploads). So a URL must be `https`.
/// Plain `http` is allowed to this device itself and nowhere else, which keeps a backend on the
/// developer's own machine and the UI tests' in-process server working.
enum TransportSecurity {
    /// The names a URL can give this device.
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    static func allows(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https":
            return true
        case "http":
            // `URL` gives an IPv6 host without its brackets, `URLComponents` with them.
            return loopbackHosts.contains(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
        default:
            return false
        }
    }
}

/// The SDK refused to send a request because ``TransportSecurity`` does not allow its URL.
struct InsecureURLError: Error, LocalizedError {
    var errorDescription: String? {
        "CatchDev only sends over https. Plain http is allowed to localhost, 127.0.0.1 and ::1 only."
    }
}

/// The API answered 429 Too Many Requests: this key, or this device within it, sent too much.
///
/// The report and upload-URL requests fail with this rather than with
/// `CatchDevError.server(status: 429)`, because the delivery needs the wait that came with it: it
/// sends nothing more to that key and endpoint until the wait is over (see
/// ``FeedbackOutbox/notBefore(_:now:)``). The delivery then passes the failure on as
/// `CatchDevError.server(status: 429)`, the error the host app has always been given.
struct TooManyRequests: Error {
    /// The wait the server asked for (``RetryAfter``), or `nil` when it didn't say in a form
    /// the SDK reads.
    let retryAfter: TimeInterval?

    /// The failure for an API answer that isn't a 2xx: this for a 429, otherwise
    /// `CatchDevError.server(status:)`.
    static func failure(for response: URLResponse?) -> Error {
        let response = response as? HTTPURLResponse
        let status = response?.statusCode ?? 0
        guard status == 429 else { return CatchDevError.server(status: status) }
        return TooManyRequests(retryAfter: RetryAfter.seconds(response?.value(forHTTPHeaderField: "Retry-After")))
    }
}

/// How the SDK reads the `retry-after` header of a 429.
///
/// The SDK must never send sooner than the server asked: it waits, and never spins. The catch.dev
/// API sends a number of seconds (60, for limits counted per minute). HTTP also allows a date
/// there; nothing the SDK talks to sends one, so a date counts as unreadable, like anything else
/// that isn't a whole number of seconds. An unreadable or missing header asks for no wait: the
/// report stays queued and the next flush (launch, reconnect, return to the foreground) tries
/// again, as for any other failed send.
enum RetryAfter {
    /// The longest wait the SDK takes from a `retry-after` header: an hour.
    ///
    /// Every limit the API has is counted per minute and asks for 60 seconds, so a longer value
    /// comes from a broken server or a proxy in front of it, not from a limit that needs it.
    /// Taken at its word, `retry-after: 604800` would hold every queued report back for a week,
    /// and the outbox drops what it can't deliver within 30 days. An hour still covers any window
    /// a rate limiter is likely to use, and a wrong value then costs a report an hour at most.
    static let maximum: TimeInterval = 60 * 60

    /// How far the device clock may step back while a wait runs without the wait being taken
    /// for the clock's doing: a minute. NTP corrections are steps of moments, and without this
    /// margin one tiny step back made a capped wait end further ahead than ``maximum``, which
    /// ``holds(until:now:)`` refuses. Shared with the Android SDK (`CLOCK_STEP_MARGIN_MS`).
    static let clockStepMargin: TimeInterval = 60

    /// Whether a wait recorded to end at `until` still holds at `now`: it hasn't ended, and it
    /// ends no further ahead than a wait can (``maximum`` plus ``clockStepMargin``). One further
    /// ahead never holds, so a clock that was set back by more than the margin, or was ahead
    /// when the wait was recorded, can't stretch a wait past that. Within that bound a wait runs
    /// on the device's clock: a step back stretches it, a step forward shortens it, and a step
    /// back past the bound ends it early. The Android SDK's rule.
    static func holds(until: Date, now: Date) -> Bool {
        now < until && until.timeIntervalSince(now) <= maximum + clockStepMargin
    }

    /// The wait `value` asks for, in seconds, at most `longest` (``maximum`` for a report). `nil`
    /// when `value` is missing or isn't a whole number of seconds.
    static func seconds(_ value: String?, atMost longest: TimeInterval = maximum) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
              value.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
              let seconds = Double(value) // never nil for digits; too many of them read as infinity
        else { return nil }
        return min(seconds, longest)
    }
}

/// How the SDK talks to the network: its own `URLSession`, never `URLSession.shared`.
///
/// A session of its own is what lets the SDK set rules the host app's session must not be made
/// to follow:
///
/// - **No redirects** (``RedirectRefusal``).
/// - **Timeouts.** `URLSession.shared` allows a request seven days. Here a request fails after
///   ``idleTimeout`` without progress and after ``requestTimeout`` in all, so a delivery always
///   ends: the outbox keeps the report and a later flush retries it.
/// - **Nothing shared with the host app.** No cookies are sent or stored, and nothing is cached
///   or kept on disk: the access key is the only credential, and it travels in a header.
enum Transport {
    /// How long a request may make no progress before it fails: `URLSession`'s own default,
    /// set here so that it is the SDK's and not whatever a session happens to come with.
    static let idleTimeout: TimeInterval = 60

    /// How long one request may take in all. Long enough to upload the largest attachment (a
    /// 50 MB recording) on a slow mobile connection.
    static let requestTimeout: TimeInterval = 15 * 60

    static let session = URLSession(
        configuration: configuration(), delegate: RedirectRefusal(), delegateQueue: nil
    )

    /// The session's settings.
    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = idleTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.waitsForConnectivity = false // offline fails at once; the outbox retries
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    /// `error` with the URL it failed on cut down to `scheme://host`.
    ///
    /// A `URLError` carries the whole URL of the request that failed. For an attachment upload
    /// that is the presigned URL: its query string is the signature that authorises a write to
    /// the bucket, and its path names the organisation and app. The error travels on, into
    /// ``CatchDevAttachmentsNotDelivered/underlyingError`` and from there into the host app's
    /// own logs, so the URL is cut down here, where the error is made. The domain, code and
    /// message are kept; everything else in `userInfo` is dropped, because the underlying
    /// errors repeat the URL.
    static func withoutRequestURL(_ error: Error) -> Error {
        let original = error as NSError
        var userInfo: [String: Any] = [NSLocalizedDescriptionKey: original.localizedDescription]
        if let url = original.userInfo[NSURLErrorFailingURLErrorKey] as? URL {
            var origin = URLComponents()
            origin.scheme = url.scheme
            origin.host = url.host
            origin.port = url.port
            userInfo[NSURLErrorFailingURLErrorKey] = origin.url
        }
        return NSError(domain: original.domain, code: original.code, userInfo: userInfo)
    }
}

/// Refuses every HTTP redirect, for API calls and uploads alike.
///
/// `URLSession` follows a redirect by default and repeats the request, custom headers and body
/// included, at the new address. That would hand the `x-access-token` header, or the bytes of an
/// attachment, to whatever host a response named. Nothing the SDK talks to needs a redirect, so
/// none is followed: the redirect response itself becomes the request's answer, and its 3xx
/// status is reported like any other failed request (the report stays queued).
final class RedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
