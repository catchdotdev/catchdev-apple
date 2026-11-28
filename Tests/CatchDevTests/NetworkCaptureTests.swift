import XCTest
@testable import CatchDev

/// What the "Failed network calls" diagnostic keeps of a URL the host app reports. The promise
/// is `scheme://host/path` and nothing else, and it has to hold for whatever string the host
/// passes in — these strings end up in a report on someone else's dashboard.
final class NetworkCaptureTests: XCTestCase {
    override func tearDown() {
        CatchDevNetworkCapture.shared.clear()
        super.tearDown()
    }

    private func assertRedacts(
        _ input: String, to expected: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(CatchDevNetworkCapture.redact(input), expected, "redacting \(input)", file: file, line: line)
    }

    func testAWellFormedURLKeepsSchemeHostAndPathOnly() {
        assertRedacts("https://api.example.com/v1/users/42", to: "https://api.example.com/v1/users/42")
        assertRedacts(
            "https://api.example.com/v1/users/42?token=SECRET&page=2#section",
            to: "https://api.example.com/v1/users/42"
        )
        assertRedacts("https://api.example.com:8443/v1/charge?x=1", to: "https://api.example.com/v1/charge")
        assertRedacts("https://api.example.com", to: "https://api.example.com")
    }

    func testCredentialsInFrontOfTheHostAreDropped() {
        assertRedacts("https://user:PASSWORD@api.example.com/path?x=1", to: "https://api.example.com/path")
        assertRedacts("https://TOKEN@api.example.com/path", to: "https://api.example.com/path")
        assertRedacts("https://user:P@SSWORD@api.example.com/path", to: "https://api.example.com/path")
        // With no scheme the parser sees no host at all, only a path (or takes `user` for one).
        assertRedacts("user:PASSWORD@api.example.com/path", to: "api.example.com/path")
        assertRedacts("//user:PASSWORD@api.example.com/path", to: "api.example.com/path")
        // An `@` further along is not a credential, and the path is part of the promise.
        assertRedacts("https://api.example.com/@handle/posts", to: "https://api.example.com/@handle/posts")
    }

    func testAFragmentIsDropped() {
        // An OAuth implicit-flow callback carries the token in the fragment.
        assertRedacts("https://api.example.com/cb#access_token=SECRET", to: "https://api.example.com/cb")
        assertRedacts("#access_token=SECRET", to: "")
    }

    /// The regression: a string with nothing left once the query was removed used to be
    /// returned exactly as it came in, query and all.
    func testAStringThatIsOnlyAQueryIsNotReturnedUnchanged() {
        assertRedacts("?token=SECRET", to: "")
        assertRedacts("?token=SECRET#frag", to: "")
        assertRedacts("", to: "")
    }

    func testARelativeURLLosesItsQueryToo() {
        assertRedacts("/v1/users/42?token=SECRET", to: "/v1/users/42")
        assertRedacts("api.example.com/p?token=SECRET", to: "api.example.com/p")
    }

    /// Strings `URLComponents` rejects (on the OS versions where it does) take a hand-written
    /// path through the function: it must cut the same things.
    func testAStringTheParserRejectsIsStillCutDown() {
        for input in [
            "https://exa mple.com/p#t=SECRET",
            "https://exa mple.com/p?token=SECRET",
            "http://[::1/p?token=SECRET",
            "https://user:PASSWORD@exa mple.com/p?x=SECRET",
            "ht!tp://exa mple.com/p%3Ftoken%3DSECRET",
            "https://exa mple.com/a%ZZb%3Ftoken%3DSECRET",
        ] {
            let redacted = CatchDevNetworkCapture.redact(input)
            for secret in ["SECRET", "PASSWORD", "?", "#", "@"] {
                XCTAssertFalse(redacted.contains(secret), "\(input) → \(redacted) still contains \(secret)")
            }
        }
        assertRedacts("https://user:PASSWORD@exa mple.com/p?x=SECRET", to: "https://exa mple.com/p")
    }

    /// A `?` or `#` that arrives percent-encoded inside the path is one all the same.
    func testAnEncodedQueryInsideThePathIsDropped() {
        assertRedacts("https://api.example.com/p%3Ftoken%3DSECRET", to: "https://api.example.com/p")
        assertRedacts("https://api.example.com/p%23access_token%3DSECRET", to: "https://api.example.com/p")
    }

    /// The path has `name=value` pairs of its own. Java servers append `;jsessionid=…` to every
    /// URL, which is a session cookie in the path.
    func testSecretsInPathParametersAreRedactedByName() {
        assertRedacts(
            "https://api.example.com/app;jsessionid=SECRET?x=1",
            to: "https://api.example.com/app;jsessionid=[redacted]"
        )
        assertRedacts(
            "https://api.example.com/files;token=SECRET;version=3/download",
            to: "https://api.example.com/files;token=[redacted];version=3/download"
        )
        assertRedacts(
            "https://storage.example.com/o/X-Amz-Signature=SECRET&X-Amz-Credential=AKID&part=2",
            to: "https://storage.example.com/o/X-Amz-Signature=[redacted]&X-Amz-Credential=[redacted]&part=2"
        )
        assertRedacts("https://api.example.com/a/page=2/b", to: "https://api.example.com/a/page=2/b")
    }

    func testWhichParameterNamesCountAsSecrets() {
        for name in [
            "token", "access_token", "id_token", "refreshToken", "key", "api_key", "apiKey", "secret",
            "client_secret", "password", "passwd", "pwd", "signature", "sig", "auth", "oauth_verifier",
            "Authorization", "session", "sessionid", "jsessionid", "PHPSESSID_session", "code", "otp_code",
            "X-Amz-Signature", "x-amz-credential", "X-Amz-Security-Token", "X-Amz-Date",
        ] {
            XCTAssertTrue(CatchDevNetworkCapture.isSecretName(name), name)
        }
        for name in ["page", "limit", "id", "version", "lang", "q", "sort", "from"] {
            XCTAssertFalse(CatchDevNetworkCapture.isSecretName(name), name)
        }
    }

    /// The host passes the strings in and all twenty records travel in one `meta` field, which
    /// the server drops whole above 16 KB.
    func testRecordsAreBoundedInLength() throws {
        let longPath = String(repeating: "segment/", count: 400)
        CatchDevNetworkCapture.shared.record(
            method: String(repeating: "get", count: 50), url: "https://api.example.com/\(longPath)?token=SECRET",
            status: 500
        )
        let record = try XCTUnwrap(CatchDevNetworkCapture.shared.snapshot().first)
        XCTAssertEqual(record.url.count, CatchDevNetworkCapture.maxURLLength)
        XCTAssertTrue(record.url.hasPrefix("https://api.example.com/segment/"))
        XCTAssertEqual(record.method.count, CatchDevNetworkCapture.maxMethodLength)
        XCTAssertEqual(record.status, 500)

        // Twenty of the longest possible records, as the report would carry them.
        for _ in 0..<40 {
            CatchDevNetworkCapture.shared.record(method: "POST", url: "https://api.example.com/\(longPath)", status: 500)
        }
        var report = FeedbackReport(message: "x")
        report.failedRequests = CatchDevNetworkCapture.shared.snapshot()
        XCTAssertEqual(report.failedRequests.count, 20)
        XCTAssertLessThan(try XCTUnwrap(report.metaJSONString).utf8.count, 10 * 1024, "well inside the 16 KB limit")
    }

    func testRecordStoresTheRedactedURL() throws {
        CatchDevNetworkCapture.shared.record(method: "post", url: "https://u:p@api.example.com/charge?card=4242#x", status: 402)
        XCTAssertEqual(
            CatchDevNetworkCapture.shared.snapshot(),
            [FailedRequest(method: "POST", url: "https://api.example.com/charge", status: 402)]
        )
    }
}
