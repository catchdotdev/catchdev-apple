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
