import XCTest
@testable import CatchDev

/// The "Shake to Report" hint, less its view (the example app's tests have that): reading the
/// config the dashboard sets, the request that asks for it, the copy kept on disk, and when the
/// hint is due.
final class ShakeHintTests: XCTestCase {
    private var servers: [LoopbackServer] = []
    private var tempDirs: [URL] = []
    private let clock = ManualClock()

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
        MockURLProtocol.handler = nil
        tempDirs.forEach { try? FileManager.default.removeItem(at: $0) }
        tempDirs = []
        super.tearDown()
    }

    // MARK: - Helpers

    private let day: TimeInterval = 24 * 60 * 60
    private let enabledBody = ##"{"shakeHint":{"enabled":true,"cornerRadius":10,"backgroundColor":"#112233","textColor":"#FAFAFA"}}"##

    private func parse(_ json: String) -> ShakeHintConfig? {
        ShakeHintConfig.parse(Data(json.utf8))
    }

    private func configuration(_ key: String = "ck_hint", _ endpoint: String = "https://api.example.com") -> Configuration {
        Configuration(apiKey: key, endpoint: URL(string: endpoint)!)
    }

    private func file() -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("catchdev-hint-\(UUID().uuidString)", isDirectory: true)
        tempDirs.append(dir)
        return dir.appendingPathComponent("shake-hint.json")
    }

    /// What the stubbed server does with each request for the config, and how many it got.
    private final class Server {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        private var _answer: (status: Int, body: String)?
        /// Sent with every answer.
        var headers: [String: String] = [:]
        /// While set, a request waits here before it is answered.
        var gate: DispatchSemaphore?

        var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
        /// `nil`: no network.
        var answer: (status: Int, body: String)? {
            get { lock.lock(); defer { lock.unlock() }; return _answer }
            set { lock.lock(); defer { lock.unlock() }; _answer = newValue }
        }

        func install() -> URLSession {
            MockURLProtocol.handler = { [self] request in
                lock.lock()
                _requests.append(request)
                let answer = _answer
                lock.unlock()
                gate?.wait()
                guard let answer else { throw URLError(.notConnectedToInternet) }
                let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: headers)!
                return (response, Data(answer.body.utf8))
            }
            return URLSession(configuration: MockURLProtocol.sessionConfiguration())
        }
    }

    private let hour: TimeInterval = 60 * 60

    private func hint(_ server: Server, file: URL) -> ShakeHint {
        ShakeHint(file: file, client: ShakeHintClient(session: server.install()), now: { self.clock.now })
    }

    /// Ask for the config and wait for the answer to be dealt with. `false`: nothing was asked.
    @discardableResult
    private func refresh(
        _ hint: ShakeHint, _ server: Server, _ configuration: Configuration,
        serverWait: @escaping (OutboxDestination) -> Bool = { _ in false },
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let before = server.requests.count
        let lines = LineLog()
        let asked = hint.refreshIfNeeded(configuration, serverWait: serverWait, log: { lines.append($0) })
        guard asked else {
            XCTAssertEqual(server.requests.count, before, "nothing may be asked", file: file, line: line)
            return false
        }
        let deadline = Date().addingTimeInterval(5)
        // Every answer, good or bad, ends in one of the two log lines.
        while !lines.lines.contains(where: { $0.contains("downloaded") }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(server.requests.count, before + 1, "one request", file: file, line: line)
        return true
    }

    // MARK: - Reading the config

    func testAConfigIsReadAsTheDashboardSetIt() {
        XCTAssertEqual(
            parse(enabledBody),
            ShakeHintConfig(enabled: true, cornerRadius: 10, backgroundColor: "#112233", textColor: "#FAFAFA")
        )
        XCTAssertEqual(
            parse(##"{"shakeHint":{"enabled":false,"cornerRadius":0,"backgroundColor":"#abcdef","textColor":"#000000"}}"##),
            ShakeHintConfig(enabled: false, cornerRadius: 0, backgroundColor: "#abcdef", textColor: "#000000"),
            "the dashboard has the hint off; a radius of 0 is a radius"
        )
        XCTAssertEqual(parse(##"{"shakeHint":{"enabled":true,"cornerRadius":7.5}}"##)?.cornerRadius, 7.5)
    }

    func testWhatIsLeftOutIsTheDefault() {
        let bare = ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: nil, textColor: nil)
        XCTAssertEqual(parse(##"{"shakeHint":{"enabled":true}}"##), bare)
        XCTAssertEqual(
            parse(##"{"shakeHint":{"enabled":true,"cornerRadius":null,"backgroundColor":null,"textColor":null}}"##), bare
        )
    }

    func testARadiusThatIsNoRadiusIsTheDefault() {
        for radius in ["-1", "24.5", "25", "1e9", "\"12\"", "true", "[12]", "{}"] {
            XCTAssertEqual(
                parse(##"{"shakeHint":{"enabled":true,"cornerRadius":\##(radius)}}"##)?.cornerRadius, 14, radius
            )
        }
        XCTAssertEqual(parse(##"{"shakeHint":{"enabled":true,"cornerRadius":24}}"##)?.cornerRadius, 24, "the most")
    }

    /// The two colours come together, as the dashboard saves them. One alone, or one that is no
    /// colour, and both are the SDK's own: a colour of the team's never meets one of ours.
    func testOneColourWithoutTheOtherIsNeither() {
        let own = ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: nil, textColor: nil)
        for color in [
            "\"112233\"", "\"#12345\"", "\"#1234567\"", "\"#GGGGGG\"", "\"#fff\"", "\"red\"", "\"\"", "\" #112233\"",
            "\"#11223３\"", "\"#１１２２３３\"", "1122867", "true", "[\"#112233\"]", "null",
        ] {
            XCTAssertEqual(
                parse(##"{"shakeHint":{"enabled":true,"backgroundColor":\##(color),"textColor":"#FAFAFA"}}"##), own,
                "background \(color)"
            )
            XCTAssertEqual(
                parse(##"{"shakeHint":{"enabled":true,"backgroundColor":"#112233","textColor":\##(color)}}"##), own,
                "text \(color)"
            )
        }
        XCTAssertEqual(parse(##"{"shakeHint":{"enabled":true,"backgroundColor":"#112233"}}"##), own, "no text colour")
        XCTAssertEqual(parse(##"{"shakeHint":{"enabled":true,"textColor":"#FAFAFA"}}"##), own, "no background")
        XCTAssertEqual(
            parse(##"{"shakeHint":{"enabled":true,"backgroundColor":"#112233","textColor":"#FAFAFA"}}"##)?.backgroundColor,
            "#112233", "precondition: both, and both are taken"
        )
    }

    func testFieldsTheSDKDoesNotKnowAreIgnored() {
        XCTAssertEqual(
            parse(##"{"later":{"a":1},"shakeHint":{"enabled":true,"position":"top","cornerRadius":8,"icon":null}}"##),
            ShakeHintConfig(enabled: true, cornerRadius: 8, backgroundColor: nil, textColor: nil)
        )
    }

    /// A body that isn't a hint config is a failed fetch, never a hint that is on.
    func testABodyThatIsNotTheConfigIsNoConfig() {
        for body in [
            "", "<html>Sign in to the network</html>", "null", "[]", "{}", ##"{"id":"uitest-123"}"##,
            ##"{"shakeHint":null}"##, ##"{"shakeHint":true}"##, ##"{"shakeHint":[]}"##, ##"{"shakeHint":{}}"##,
            ##"{"shakeHint":{"cornerRadius":14}}"##, ##"{"shakeHint":{"enabled":1}}"##, ##"{"shakeHint":{"enabled":0}}"##,
            ##"{"shakeHint":{"enabled":"true"}}"##, ##"{"shakeHint":{"enabled":null}}"##,
            ##"{"enabled":true}"##, ##"{"shakeHint":{"enabled":true}"##,
        ] {
            XCTAssertNil(parse(body), body)
        }
    }

    func testTheColourComponents() {
        XCTAssertEqual(ShakeHintConfig.components(of: "#18181B").map { [$0.red, $0.green, $0.blue] }, [24, 24, 27])
        XCTAssertEqual(ShakeHintConfig.components(of: "#fafafa").map { [$0.red, $0.green, $0.blue] }, [250, 250, 250])
        XCTAssertNil(ShakeHintConfig.components(of: "18181B"))
    }

    // MARK: - The request

    /// GET, the path, the key, the SDK's version, and nothing of the device, the app or its user.
    func testTheRequestIsAGetWithTheAccessKeyAndNothingElse() throws {
        let request = ShakeHintClient().makeRequest(
            configuration: configuration("ck_the_key", "https://feedback.example.com/base/")
        )
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "https://feedback.example.com/base/api/v1/feedback/config")
        XCTAssertNil(request.url?.query, "no query")
        XCTAssertNil(request.httpBody, "no body")
        XCTAssertNil(request.httpBodyStream, "no body")
        XCTAssertEqual(
            request.allHTTPHeaderFields,
            [
                "x-access-token": "ck_the_key", "X-CatchDev-Internal": "1",
                "User-Agent": "catchdev-apple/\(SDKInfo.version)", "Accept-Language": "en",
            ],
            "the key, the constant every request of the SDK has, and the two headers that would otherwise name the app and the device's languages"
        )
        XCTAssertEqual(request.timeoutInterval, 15, "nobody waits for it: not an upload's quarter of an hour")
    }

    /// As it leaves, through the SDK's own session, to a real listener: every header, and each
    /// one's value. Left alone, `URLSession` sends `User-Agent: <app>/<build> CFNetwork/… Darwin/…`
    /// and the device's languages in `Accept-Language`.
    func testWhatReachesTheServer() throws {
        let server = try LoopbackServer { _ in LoopbackServer.Response(status: 200, body: Data(self.enabledBody.utf8)) }
        servers.append(server)
        let done = expectation(description: "answered")
        var result: Result<ShakeHintConfig, ShakeHintClient.Failure>?
        ShakeHintClient().fetch(configuration: Configuration(apiKey: "ck_real", endpoint: server.url)) {
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 10)

        XCTAssertEqual(try result?.get().backgroundColor, "#112233")
        XCTAssertEqual(server.requests.count, 1)
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/api/v1/feedback/config")
        XCTAssertTrue(request.body.isEmpty, "no body")
        XCTAssertEqual(
            request.headers,
            [
                "x-access-token": "ck_real",
                "x-catchdev-internal": "1",
                "user-agent": "catchdev-apple/\(SDKInfo.version)",
                "accept-language": "en",
                // What HTTP itself needs, the same from every device.
                "host": "127.0.0.1:\(server.port)",
                "accept": "*/*",
                "accept-encoding": "gzip, deflate",
                "connection": "keep-alive",
            ],
            "every header that leaves, and nothing of the device or the app in any"
        )
    }

    /// The request carries the access key, so it goes over https, or to this device, or not at all.
    func testTheConfigIsNotAskedForOverPlainHTTP() {
        let server = Server()
        server.answer = (200, enabledBody)
        let client = ShakeHintClient(session: server.install())
        for endpoint in ["http://api.example.com", "http://192.168.1.20:4000", "ftp://localhost"] {
            let done = expectation(description: endpoint)
            client.fetch(configuration: configuration("ck_must_not_leak", endpoint)) { result in
                if case .failure(let failure) = result, case CatchDevError.transport(let error) = failure.reason,
                   error is InsecureURLError {} else {
                    XCTFail("\(endpoint): expected the request to be refused, got \(result)")
                }
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
        }
        XCTAssertEqual(server.requests.count, 0, "nothing may leave")

        let local = expectation(description: "this device")
        client.fetch(configuration: configuration("ck_local", "http://127.0.0.1:4000")) { result in
            XCTAssertNotNil(try? result.get(), "plain http to this device is allowed")
            local.fulfill()
        }
        wait(for: [local], timeout: 5)
        XCTAssertEqual(server.requests.count, 1)
    }

    /// A redirect would carry the key to wherever it names. It isn't followed: it is a failed fetch.
    func testARedirectIsNotFollowed() throws {
        let elsewhere = try LoopbackServer { _ in LoopbackServer.Response(status: 200, body: Data(self.enabledBody.utf8)) }
        let redirector = try LoopbackServer { request in
            LoopbackServer.Response(status: 302, headers: ["Location": elsewhere.urlAsLocalhost.absoluteString + request.path])
        }
        servers += [elsewhere, redirector]
        let done = expectation(description: "answered")
        ShakeHintClient().fetch(configuration: Configuration(apiKey: "ck_real", endpoint: redirector.url)) { result in
            if case .failure(let failure) = result, case CatchDevError.server(status: 302) = failure.reason {} else {
                XCTFail("got \(result)")
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(elsewhere.requests.count, 0, "the key must not follow a redirect")
    }

    func testEveryAnswerButA200WithAConfigIsAFailure() {
        let server = Server()
        let client = ShakeHintClient(session: server.install())
        let answers: [(Int, String)] = [
            (401, ##"{"message":"Unauthorized"}"##), (404, "Not found"), (429, enabledBody), (500, enabledBody),
            (503, ""), (204, ""), (201, enabledBody), (200, "{}"), (200, "<html></html>"),
        ]
        for (status, body) in answers {
            server.answer = (status, body)
            let done = expectation(description: "\(status)")
            client.fetch(configuration: configuration()) { result in
                XCTAssertNil(try? result.get(), "\(status) \(body)")
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
        }
        server.answer = nil
        let offline = expectation(description: "offline")
        client.fetch(configuration: configuration()) { result in
            if case .failure(let failure) = result, case CatchDevError.transport = failure.reason {} else {
                XCTFail("got \(result)")
            }
            offline.fulfill()
        }
        wait(for: [offline], timeout: 5)
        XCTAssertEqual(server.requests.count, answers.count + 1, "one request each: none is repeated")
    }

    // MARK: - The copy on disk

    /// Nothing on disk and no answer: no config, so no hint. Then the answer comes.
    func testThereIsNoConfigUntilOneWasDownloaded() {
        let server = Server()
        let hint = hint(server, file: file())
        XCTAssertNil(hint.config(for: configuration()), "nothing on disk")

        server.answer = nil // no network
        refresh(hint, server, configuration())
        XCTAssertNil(hint.config(for: configuration()), "a fetch that failed leaves no config")

        clock.advance(seconds: hour)
        server.answer = (200, enabledBody)
        var told = 0
        hint.onConfig = { told += 1 }
        refresh(hint, server, configuration())
        XCTAssertEqual(hint.config(for: configuration())?.backgroundColor, "#112233")
        XCTAssertEqual(told, 1, "whoever shows the hint is told that a config is there")
    }

    /// The next launch has the config at once, from the file, and asks for nothing.
    func testTheConfigIsKeptOnDiskAndIsNotAskedForAgainWithinADay() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        refresh(hint(server, file: path), server, configuration())

        clock.advance(seconds: day - 1)
        let relaunched = hint(server, file: path)
        XCTAssertEqual(relaunched.config(for: configuration())?.cornerRadius, 10, "read from the file")
        XCTAssertFalse(refresh(relaunched, server, configuration()), "younger than a day: not asked for again")
        XCTAssertEqual(server.requests.count, 1)
    }

    func testAConfigADayOldIsAskedForAgainAndReplaced() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration())

        clock.advance(seconds: day)
        server.answer = (200, ##"{"shakeHint":{"enabled":false}}"##)
        XCTAssertEqual(hint.config(for: configuration())?.enabled, true, "the old one serves meanwhile")
        XCTAssertTrue(refresh(hint, server, configuration()), "a day old: asked for again")
        XCTAssertEqual(hint.config(for: configuration())?.enabled, false, "the dashboard turned the hint off")
        XCTAssertEqual(self.hint(server, file: path).config(for: configuration())?.enabled, false, "and so says the file")

        XCTAssertFalse(refresh(hint, server, configuration()), "fresh again")
    }

    /// No network, 401, 404, 429, 5xx, a body that is no config: the old config stays, and the
    /// server is left alone for an hour. Nothing else is in the way of the second call here: the
    /// first request has ended.
    func testAFetchThatFailsKeepsTheOldConfigAndIsNotRepeatedForAnHour() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration())
        let kept = hint.config(for: configuration())

        let failures: [(Int, String)?] = [nil, (401, "{}"), (404, ""), (429, ""), (500, ""), (503, enabledBody), (200, "{}")]
        clock.advance(seconds: day)
        for failure in failures {
            server.answer = failure
            XCTAssertTrue(refresh(hint, server, configuration()), "asked: \(String(describing: failure))")
            XCTAssertEqual(hint.config(for: configuration()), kept, "the old config stays: \(String(describing: failure))")
            XCTAssertEqual(self.hint(server, file: path).config(for: configuration()), kept, "on disk too")

            XCTAssertFalse(refresh(hint, server, configuration()), "not again at once")
            clock.advance(seconds: hour - 1)
            XCTAssertFalse(refresh(hint, server, configuration()), "not again within the hour")
            clock.advance(seconds: 1)
        }
        XCTAssertEqual(server.requests.count, 1 + failures.count, "one request for each call that asked")
    }

    /// The wait is in the file: closing the app and opening it again doesn't start it over.
    func testTheWaitAfterAFailureHoldsOverALaunch() {
        let server = Server()
        server.answer = (404, "")
        let path = file()
        refresh(hint(server, file: path), server, configuration())

        clock.advance(seconds: hour - 1)
        XCTAssertFalse(refresh(hint(server, file: path), server, configuration()), "the next launch, within the hour")
        XCTAssertTrue(refresh(hint(server, file: path), server, configuration("ck_other")), "another key was never refused")
        server.answer = (404, "")
        clock.advance(seconds: 1)
        XCTAssertTrue(refresh(hint(server, file: path), server, configuration()), "an hour later")
    }

    /// An app that is opened every five minutes for twelve hours, and a server that has no such
    /// route, takes no key, or is broken: one request an hour, not one at every return.
    func testAServerThatAlwaysRefusesIsAskedOnceAnHour() {
        for status in [404, 401, 500] {
            let server = Server()
            server.answer = (status, "")
            let path = file()
            var hint = hint(server, file: path)
            for visit in 0..<144 {
                // Every third visit is a new launch.
                if visit % 3 == 0 { hint = self.hint(server, file: path) }
                refresh(hint, server, configuration())
                clock.advance(seconds: 5 * 60)
            }
            XCTAssertEqual(server.requests.count, 12, "\(status): 144 visits in 12 hours")
        }
    }

    /// A 429 that names a wait gets that wait, when it is longer than the hour, and at most a day.
    func testA429sRetryAfterIsHonoured() {
        for (header, wait) in [("7200", 2 * hour), ("60", hour), ("604800", day), ("soon", hour)] {
            let server = Server()
            server.answer = (429, "")
            server.headers = ["Retry-After": header]
            let path = file()
            let hint = hint(server, file: path)
            refresh(hint, server, configuration())
            clock.advance(seconds: wait - 1)
            XCTAssertFalse(refresh(hint, server, configuration()), "retry-after \(header): a second early")
            XCTAssertFalse(refresh(self.hint(server, file: path), server, configuration()), "\(header): in the next launch too")
            clock.advance(seconds: 1)
            XCTAssertTrue(refresh(hint, server, configuration()), "retry-after \(header): when it is over")
        }
        // Only a 429's: a 503 with the header waits the hour.
        let server = Server()
        server.answer = (503, "")
        server.headers = ["Retry-After": "7200"]
        let hint = hint(server, file: file())
        refresh(hint, server, configuration())
        clock.advance(seconds: hour)
        XCTAssertTrue(refresh(hint, server, configuration()))
    }

    /// The clock was set back while a wait ran: it can't be told, so the server is asked.
    func testAWaitFromAheadOfTheClockIsOver() {
        let server = Server()
        server.answer = (500, "")
        let hint = hint(server, file: file())
        refresh(hint, server, configuration())
        clock.advance(seconds: -30)
        XCTAssertFalse(refresh(hint, server, configuration()), "a correction of moments is no reason")
        clock.advance(days: -3)
        XCTAssertTrue(refresh(hint, server, configuration()))
    }

    /// A config is a few hundred bytes. A body past 64 KB is not read as one.
    func testABodyTooLargeToBeAConfigIsAFailure() {
        let server = Server()
        let client = ShakeHintClient(session: server.install())
        let padding = String(repeating: " ", count: ShakeHintClient.maximumBody)
        for (body, read) in [(enabledBody + padding, false), (enabledBody + padding.dropLast(enabledBody.utf8.count), true)] {
            server.answer = (200, body)
            let done = expectation(description: "\(body.utf8.count)")
            client.fetch(configuration: configuration()) { result in
                XCTAssertEqual((try? result.get()) != nil, read, "\(body.utf8.count) bytes")
                done.fulfill()
            }
            wait(for: [done], timeout: 5)
        }
    }

    /// A body too large is refused as it arrives: the server is stopped at the first byte too
    /// many, long before the request's 15 seconds, and nothing of it is held.
    func testABodyTooLargeIsStoppedAsItArrives() {
        PouringProtocol.reset(announcing: nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PouringProtocol.self]
        let client = ShakeHintClient(session: URLSession(configuration: configuration))
        let done = expectation(description: "refused")
        let started = Date()
        client.fetch(configuration: self.configuration()) { result in
            guard case .failure(let failure) = result else { return XCTFail("a body without end is no config") }
            XCTAssertTrue(failure.reason is ShakeHintConfigUnreadable, "\(failure.reason)")
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "not at the request's deadline")
        XCTAssertTrue(wait(until: { PouringProtocol.stopped }), "the server is stopped")
        XCTAssertLessThan(PouringProtocol.sent, 20 * ShakeHintClient.maximumBody, "and was not listened to for long")
    }

    /// A server that says how much it will send, and that it is too much, is not listened to at
    /// all.
    func testABodyAnnouncedAsTooLargeIsNotRead() {
        PouringProtocol.reset(announcing: 10_000_000)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PouringProtocol.self]
        let client = ShakeHintClient(session: URLSession(configuration: configuration))
        let done = expectation(description: "refused")
        let started = Date()
        client.fetch(configuration: self.configuration()) { result in
            guard case .failure(let failure) = result else { return XCTFail("10 MB is no config") }
            XCTAssertTrue(failure.reason is ShakeHintConfigUnreadable, "\(failure.reason)")
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        // `URLSession` hands on the headers of an answer from a `URLProtocol` with its first bytes.
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertLessThanOrEqual(
            PouringProtocol.sent, 2 * 16 * 1024, "refused at its headers, before 64 KB of it had come"
        )
    }

    private func wait(until condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        return condition()
    }

    /// The answer arrives at about the moment the deadline ends the request: `completion` runs
    /// once, with one or the other, every time.
    func testADeadlineThatMeetsTheAnswerCompletesOnce() {
        let body = Data(enabledBody.utf8)
        let lock = NSLock()
        for round in 0..<200 {
            let delay = Double(round % 30) / 1000 // 0 to 29 ms, around the 15 ms deadline
            MockURLProtocol.handler = { request in
                Thread.sleep(forTimeInterval: delay)
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
            }
            let client = ShakeHintClient(session: URLSession(configuration: MockURLProtocol.sessionConfiguration()), timeout: 0.015)
            var calls = 0
            let done = expectation(description: "round \(round)")
            client.fetch(configuration: configuration()) { _ in
                lock.lock(); calls += 1; let first = calls == 1; lock.unlock()
                if first { done.fulfill() }
            }
            wait(for: [done], timeout: 5)
            Thread.sleep(forTimeInterval: 0.03) // a second call would have come by now
            lock.lock(); XCTAssertEqual(calls, 1, "round \(round)"); lock.unlock()
        }
        MockURLProtocol.handler = nil
    }

    /// After a request that the deadline ended, the next one is not held up: a server that never
    /// finishes is asked once an hour.
    func testAServerThatNeverFinishesIsAskedOnceAnHour() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TricklingProtocol.self]
        let clock = ManualClock()
        let hint = ShakeHint(
            file: file(), client: ShakeHintClient(session: URLSession(configuration: configuration), timeout: 0.3),
            now: { clock.now }
        )
        var asked = 0
        for _ in 0..<36 { // every 5 minutes for 3 hours
            let ended = expectation(description: "ended")
            let went = hint.refreshIfNeeded(self.configuration(), log: { if $0.contains("could not be downloaded") { ended.fulfill() } })
            if went { asked += 1 } else { ended.fulfill() }
            wait(for: [ended], timeout: 5)
            clock.advance(seconds: 5 * 60)
        }
        XCTAssertEqual(asked, 3)
    }

    /// A server that answers and then sends a byte now and then keeps a request "making
    /// progress" for as long as it likes. The request ends by itself all the same.
    func testARequestThatNeverEndsIsEnded() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TricklingProtocol.self]
        let client = ShakeHintClient(session: URLSession(configuration: configuration), timeout: 0.5)
        let done = expectation(description: "ended")
        let started = Date()
        client.fetch(configuration: self.configuration()) { result in
            XCTAssertNil(try? result.get())
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.4, "precondition: it ran until it was ended")
    }

    /// Only this is in the way of the second call: the first request is still out, so nothing
    /// has been answered or refused yet.
    func testNeverTwoRequestsAtOnce() {
        let server = Server()
        server.answer = (200, enabledBody)
        let gate = DispatchSemaphore(value: 0)
        server.gate = gate
        let hint = hint(server, file: file())
        let stored = expectation(description: "stored")
        hint.onConfig = { stored.fulfill() }

        XCTAssertTrue(hint.refreshIfNeeded(configuration()))
        for _ in 0..<5 {
            XCTAssertFalse(hint.refreshIfNeeded(configuration()), "one is on its way")
        }
        gate.signal()
        wait(for: [stored], timeout: 5)
        server.gate = nil
        // Whatever else got out must not wait here for ever.
        for _ in 0..<10 { gate.signal() }
        XCTAssertEqual(server.requests.count, 1)
    }

    /// The SDK is started with another key while the first key's request is out. The second
    /// key's config is asked for when that request ends, not at some later return to the app.
    func testASecondKeyIsAskedForWhenTheFirstKeysRequestEnds() {
        let server = Server()
        server.answer = (200, enabledBody)
        let gate = DispatchSemaphore(value: 0)
        server.gate = gate
        let hint = hint(server, file: file())
        let both = expectation(description: "both stored")
        both.expectedFulfillmentCount = 2
        hint.onConfig = { both.fulfill() }

        XCTAssertTrue(hint.refreshIfNeeded(configuration("ck_first")))
        XCTAssertFalse(hint.refreshIfNeeded(configuration("ck_between")), "one is on its way")
        XCTAssertFalse(hint.refreshIfNeeded(configuration("ck_second")), "one is on its way")
        gate.signal()
        gate.signal()
        wait(for: [both], timeout: 5)
        server.gate = nil
        for _ in 0..<10 { gate.signal() }
        XCTAssertEqual(
            server.requests.map { $0.value(forHTTPHeaderField: "x-access-token") }, ["ck_first", "ck_second"],
            "the key the SDK was last started with, once"
        )
        XCTAssertNotNil(hint.config(for: configuration("ck_second")))
    }

    /// A config is the answer for one key at one endpoint. Another key's app has its own.
    func testAConfigBelongsToItsKeyAndEndpoint() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration("ck_a"))

        XCTAssertNotNil(hint.config(for: configuration("ck_a")))
        XCTAssertNotNil(hint.config(for: configuration("ck_a", "HTTPS://API.example.com/")), "the same endpoint, spelled otherwise")
        XCTAssertNil(hint.config(for: configuration("ck_b")), "another key")
        XCTAssertNil(hint.config(for: configuration("ck_a", "https://staging.example.com")), "another endpoint")

        // Started with the other key: asked for at once, though the config on disk is fresh.
        server.answer = (200, ##"{"shakeHint":{"enabled":false}}"##)
        XCTAssertTrue(refresh(hint, server, configuration("ck_b")), "another key's config is not this key's")
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "x-access-token"), "ck_b")
        XCTAssertEqual(hint.config(for: configuration("ck_b"))?.enabled, false)
        XCTAssertNil(hint.config(for: configuration("ck_a")), "one config is kept: the last key's")
    }

    /// The key is not in the file: its hash tells two keys apart.
    func testTheFileDoesNotHoldTheAccessKey() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration("ck_secret_key_value"))
        hint.markShown()
        let text = try String(contentsOf: path, encoding: .utf8)
        XCTAssertFalse(text.contains("ck_secret_key_value"))
        XCTAssertTrue(text.contains("#112233"), "precondition: the config is in it")
    }

    /// A 429 asked the SDK to send nothing for now. The config waits with the reports.
    func testNothingIsAskedWhileAServerWaitHolds() {
        let server = Server()
        server.answer = (200, enabledBody)
        let hint = hint(server, file: file())
        var asked: [OutboxDestination] = []
        XCTAssertFalse(refresh(hint, server, configuration(), serverWait: { asked.append($0); return true }))
        XCTAssertEqual(asked, [OutboxDestination(configuration: configuration())])
        XCTAssertTrue(refresh(hint, server, configuration()), "the wait is over: asked, with no gap to sit out")
    }

    /// The clock was set back: how old the config is can't be told, so it is asked for again.
    func testAConfigFromAheadOfTheClockIsAskedForAgain() {
        let server = Server()
        server.answer = (200, enabledBody)
        let hint = hint(server, file: file())
        refresh(hint, server, configuration())

        clock.advance(seconds: -30)
        XCTAssertFalse(refresh(hint, server, configuration()), "a correction of moments is no reason")
        clock.advance(days: -3)
        XCTAssertTrue(refresh(hint, server, configuration()))
    }

    func testADamagedFileIsNoConfig() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        for damaged in ["{\"cached\":{\"config\":", "", "null", "[]", "{\"lastShown\":\"yesterday\"}"] {
            let path = file()
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(damaged.utf8).write(to: path)
            let hint = hint(server, file: path)
            XCTAssertNil(hint.config(for: configuration()), damaged)
            XCTAssertTrue(hint.isDue(intervalDays: 7), damaged)
            XCTAssertTrue(refresh(hint, server, configuration()), damaged)
            XCTAssertNotNil(self.hint(server, file: path).config(for: configuration()), "written over: \(damaged)")
        }
    }

    /// A stored config without `enabled`, or with one that isn't `true` or `false`, can't be
    /// used: it is asked for again. When the hint was last seen is kept, so it doesn't come back
    /// before its interval is over.
    func testAStoredConfigThatCannotBeReadKeepsWhenTheHintWasSeen() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        for (name, enabled) in [("no enabled", nil), ("enabled is a string", "yes" as Any?)] {
            let path = file()
            let before = hint(server, file: path)
            refresh(before, server, configuration())
            before.markShown()
            var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
            var cached = try XCTUnwrap(record["cached"] as? [String: Any])
            var config = try XCTUnwrap(cached["config"] as? [String: Any])
            XCTAssertEqual(config["enabled"] as? Bool, true, "precondition")
            config["enabled"] = enabled
            cached["config"] = config
            record["cached"] = cached
            try JSONSerialization.data(withJSONObject: record).write(to: path)

            let after = hint(server, file: path)
            XCTAssertNil(after.config(for: configuration()), name)
            XCTAssertFalse(after.isDue(intervalDays: 7), "seen moments ago, and not due again: \(name)")
            XCTAssertTrue(refresh(after, server, configuration()), "asked for again: \(name)")
            XCTAssertNotNil(after.config(for: configuration()), name)
        }
    }

    /// Before the first unlock after a restart the file is there and can't be read. That is not
    /// an empty file: what it says about the last hint must outlive such a launch.
    func testAFileThatCannotBeReadYetIsNotTakenForEmptyNorWrittenOver() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let before = hint(server, file: path)
        refresh(before, server, configuration())
        before.markShown()
        let stored = try Data(contentsOf: path)

        // Locked.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path) }
        clock.advance(days: 1)
        let hint = hint(server, file: path)
        XCTAssertNil(hint.config(for: configuration()), "nothing can be read: no config, so no hint")
        server.answer = (200, ##"{"shakeHint":{"enabled":false}}"##)
        refresh(hint, server, configuration())
        XCTAssertEqual(hint.config(for: configuration())?.enabled, false, "the answer serves this launch")

        // Unlocked: the same launch reads it now.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        XCTAssertFalse(hint.isDue(intervalDays: 7), "shown a day ago, as the file says")
        XCTAssertEqual(hint.config(for: configuration())?.enabled, false, "and this launch's answer is the newer one")
        let relaunched = self.hint(server, file: path)
        XCTAssertFalse(relaunched.isDue(intervalDays: 7), "the next launch too")
        XCTAssertEqual(relaunched.config(for: configuration())?.enabled, false)

        // And one that stays locked for a whole launch is as it was after it.
        try stored.write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path.path)
        let locked = self.hint(server, file: path)
        clock.advance(days: 1)
        refresh(locked, server, configuration())
        locked.markShown()
        XCTAssertFalse(locked.isDue(intervalDays: 7), "shown in this launch: kept in memory")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        XCTAssertEqual(try Data(contentsOf: path), stored, "not written over")
    }

    /// A folder nothing can be written to (a full disk): the hint is still shown once, not at
    /// every return to the app.
    func testAFolderThatCannotBeWrittenDoesNotBringTheHintBackInOneLaunch() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let folder = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        let hint = hint(server, file: path)
        refresh(hint, server, configuration())
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path), "precondition: nothing could be written")
        XCTAssertNotNil(hint.config(for: configuration()), "the config serves this launch")
        XCTAssertFalse(refresh(hint, server, configuration()), "and is not asked for again in it")
        XCTAssertTrue(hint.isDue(intervalDays: 7))
        hint.markShown()
        XCTAssertFalse(hint.isDue(intervalDays: 7), "shown once in this launch")
        clock.advance(days: 6)
        XCTAssertFalse(hint.isDue(intervalDays: 7))
    }

    /// Nothing to carry to another device or restore from a backup, and protected as the outbox is.
    func testTheFileStaysOutOfBackupsAndIsProtected() throws {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration())
        XCTAssertEqual(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // An atomic write puts a new file in the old one's place: it must be excluded again.
        hint.markShown()
        XCTAssertEqual(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // What the protection is can only be read on a device. Here: the options the file is
        // written with.
        XCTAssertTrue(ShakeHint.writeOptions.contains(.atomic))
        XCTAssertTrue(ShakeHint.writeOptions.contains(.completeFileProtectionUntilFirstUserAuthentication))
    }

    // MARK: - When the hint is due

    func testTheIntervalDecision() {
        let now = Date()
        func due(_ lastShown: Date?, days: Int, shownThisLaunch: Bool = false) -> Bool {
            ShakeHintSchedule.isDue(lastShown: lastShown, now: now, intervalDays: days, shownThisLaunch: shownThisLaunch)
        }
        XCTAssertTrue(due(nil, days: 7), "never shown")
        XCTAssertFalse(due(now.addingTimeInterval(-6 * day), days: 7), "shown 6 days ago")
        XCTAssertFalse(due(now.addingTimeInterval(-7 * day + 1), days: 7), "a second short of 7 days")
        XCTAssertTrue(due(now.addingTimeInterval(-7 * day), days: 7), "7 days ago")
        XCTAssertTrue(due(now.addingTimeInterval(-8 * day), days: 7), "shown 8 days ago")
        XCTAssertFalse(due(now, days: 7, shownThisLaunch: true), "just shown")
        XCTAssertFalse(due(now.addingTimeInterval(-1.5 * day), days: 2))
        XCTAssertTrue(due(now.addingTimeInterval(-1.5 * day), days: 1))

        // 0, and what counts as 0: once in every launch, whenever it was last shown.
        for days in [0, -1, -7, Int.min] {
            XCTAssertTrue(due(nil, days: days), "\(days)")
            XCTAssertTrue(due(now, days: days), "\(days): shown a moment ago, by the launch before")
            XCTAssertFalse(due(now, days: days, shownThisLaunch: true), "\(days): not twice in one launch")
        }
        XCTAssertFalse(due(now.addingTimeInterval(-1), days: Int.max), "no overflow")

        // The clock was set back: "last shown" lies ahead. The interval can't be told, so it shows.
        XCTAssertTrue(due(now.addingTimeInterval(3 * day), days: 7), "the clock was set back 3 days")
        XCTAssertTrue(due(now.addingTimeInterval(400 * day), days: 7), "or a year: the hint is not gone for a year")
        XCTAssertFalse(due(now.addingTimeInterval(30), days: 7), "a correction of moments is not a clock set back")
    }

    /// When it was last shown is in the file, for the next launch, and belongs to the device,
    /// not to a key.
    func testWhenTheHintWasShownIsKeptAcrossLaunchesAndKeys() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let first = hint(server, file: path)
        refresh(first, server, configuration("ck_a"))
        XCTAssertTrue(first.isDue(intervalDays: 7), "never shown")
        first.markShown()
        XCTAssertFalse(first.isDue(intervalDays: 7))
        XCTAssertFalse(first.isDue(intervalDays: 0), "with 0: not twice in one launch")
        XCTAssertNotNil(first.config(for: configuration("ck_a")), "marking it shown keeps the config")

        clock.advance(days: 6)
        let relaunched = hint(server, file: path)
        XCTAssertFalse(relaunched.isDue(intervalDays: 7), "6 days later, in the next launch")
        XCTAssertTrue(relaunched.isDue(intervalDays: 0), "with 0: every launch")
        refresh(relaunched, server, configuration("ck_b"))
        XCTAssertFalse(relaunched.isDue(intervalDays: 7), "another key's config doesn't bring the hint back early")

        clock.advance(days: 2)
        XCTAssertTrue(relaunched.isDue(intervalDays: 7), "8 days later")
        relaunched.markShown()
        clock.advance(days: -3)
        XCTAssertTrue(hint(server, file: path).isDue(intervalDays: 7), "the clock was set back")
    }

    /// The hint counts as shown once it was there to be read. One that is cut short (the app
    /// is left, the reporter opens) is still due, and comes again: three times in a launch at most.
    func testAHintThatWasCutShortIsStillDueButNotForEver() {
        let server = Server()
        server.answer = (200, enabledBody)
        let path = file()
        let hint = hint(server, file: path)
        refresh(hint, server, configuration())

        for attempt in 1...ShakeHint.attemptsPerLaunch {
            XCTAssertTrue(hint.isDue(intervalDays: 7), "attempt \(attempt)")
            XCTAssertTrue(hint.isDue(intervalDays: 0), "attempt \(attempt)")
            hint.noteAttempt()
        }
        XCTAssertEqual(ShakeHint.attemptsPerLaunch, 3)
        XCTAssertFalse(hint.isDue(intervalDays: 7), "three hints were cut short: no fourth in this launch")
        XCTAssertFalse(hint.isDue(intervalDays: 0))
        XCTAssertTrue(self.hint(server, file: path).isDue(intervalDays: 7), "none was seen: due in the next launch")
    }

    // MARK: - The options

    func testTheOptionsAndTheirDefaults() {
        addTeardownBlock {
            CatchDev.isShakeHintEnabled = true
            CatchDev.shakeHintIntervalDays = 7
        }
        XCTAssertTrue(CatchDev.isShakeHintEnabled, "on unless the app turns it off")
        XCTAssertEqual(CatchDev.shakeHintIntervalDays, 7)

        CatchDev.isShakeHintEnabled = false
        XCTAssertFalse(CatchDev.isShakeHintEnabled)
        CatchDev.shakeHintIntervalDays = 30
        XCTAssertEqual(CatchDev.shakeHintIntervalDays, 30)
        CatchDev.shakeHintIntervalDays = 0
        XCTAssertEqual(CatchDev.shakeHintIntervalDays, 0)
        CatchDev.shakeHintIntervalDays = -5
        XCTAssertEqual(CatchDev.shakeHintIntervalDays, 0, "a negative number counts as 0")
    }
}

/// Answers 200 and then sends one byte every 50 ms until it is stopped.
private final class TricklingProtocol: URLProtocol {
    private var timer: DispatchSourceTimer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: 0.05)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(" ".utf8))
        }
        timer.resume()
        self.timer = timer
    }

    override func stopLoading() {
        timer?.cancel()
        timer = nil
    }
}

/// Answers 200 and then pours 16 KB every 5 ms until it is stopped. With `announcing`, it says
/// that many bytes will come (`Content-Length`), and pours slowly, so that a client that reads on
/// is seen to.
private final class PouringProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var announced: Int?
    private static var _sent = 0
    private static var _stopped = false
    private var timer: DispatchSourceTimer?

    static var sent: Int { lock.lock(); defer { lock.unlock() }; return _sent }
    static var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }

    static func reset(announcing: Int?) {
        lock.lock(); defer { lock.unlock() }
        announced = announcing
        _sent = 0
        _stopped = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock(); let announced = Self.announced; Self.lock.unlock()
        let headers = announced.map { ["Content-Length": String($0)] }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 0x20, count: 16 * 1024)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: announced == nil ? 0.005 : 0.2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Self.lock.lock(); Self._sent += chunk.count; Self.lock.unlock()
            self.client?.urlProtocol(self, didLoad: chunk)
        }
        timer.resume()
        self.timer = timer
    }

    override func stopLoading() {
        timer?.cancel()
        timer = nil
        Self.lock.lock(); Self._stopped = true; Self.lock.unlock()
    }
}
