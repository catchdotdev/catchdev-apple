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
                let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
                return (response, Data(answer.body.utf8))
            }
            return URLSession(configuration: MockURLProtocol.sessionConfiguration())
        }
    }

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

    /// One bad colour costs that colour only: the other, and the hint, stay.
    func testAColourThatIsNoColourIsTheSDKsOwn() {
        for color in [
            "\"112233\"", "\"#12345\"", "\"#1234567\"", "\"#GGGGGG\"", "\"#fff\"", "\"red\"", "\"\"", "\" #112233\"",
            "\"#11223３\"", "\"#１１２２３３\"", "1122867", "true", "[\"#112233\"]",
        ] {
            let config = parse(##"{"shakeHint":{"enabled":true,"backgroundColor":\##(color),"textColor":"#FAFAFA"}}"##)
            XCTAssertEqual(
                config, ShakeHintConfig(enabled: true, cornerRadius: 14, backgroundColor: nil, textColor: "#FAFAFA"), color
            )
        }
        XCTAssertNil(parse(##"{"shakeHint":{"enabled":true,"textColor":"#12"}}"##)?.textColor)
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

    /// GET, the path, the key, and nothing of the device, the app or its user.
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
            request.allHTTPHeaderFields, ["x-access-token": "ck_the_key", "X-CatchDev-Internal": "1"],
            "the key, and the constant every request of the SDK has"
        )
    }

    /// As it leaves, through the SDK's own session, to a real listener: what `URLSession` adds
    /// is the only thing beside the key.
    func testWhatReachesTheServer() throws {
        let server = try LoopbackServer { _ in LoopbackServer.Response(status: 200, body: Data(self.enabledBody.utf8)) }
        servers.append(server)
        let done = expectation(description: "answered")
        var result: Result<ShakeHintConfig, Error>?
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
        XCTAssertEqual(request.headers["x-access-token"], "ck_real")
        XCTAssertTrue(request.body.isEmpty, "no body")
        XCTAssertNil(request.headers["cookie"])
        let known: Set<String> = [
            "x-access-token", "x-catchdev-internal", "host", "accept", "accept-language", "accept-encoding",
            "user-agent", "connection",
        ]
        XCTAssertEqual(Set(request.headers.keys).subtracting(known), [], "headers nobody expected")
    }

    /// The request carries the access key, so it goes over https, or to this device, or not at all.
    func testTheConfigIsNotAskedForOverPlainHTTP() {
        let server = Server()
        server.answer = (200, enabledBody)
        let client = ShakeHintClient(session: server.install())
        for endpoint in ["http://api.example.com", "http://192.168.1.20:4000", "ftp://localhost"] {
            let done = expectation(description: endpoint)
            client.fetch(configuration: configuration("ck_must_not_leak", endpoint)) { result in
                if case .failure(CatchDevError.transport(let error)) = result, error is InsecureURLError {} else {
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
            if case .failure(CatchDevError.server(status: 302)) = result {} else { XCTFail("got \(result)") }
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
            if case .failure(CatchDevError.transport) = result {} else { XCTFail("got \(result)") }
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

        clock.advance(seconds: ShakeHint.retryGap)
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
    /// request is not repeated until the next call that comes a while later.
    func testAFetchThatFailsKeepsTheOldConfigAndIsNotRepeatedAtOnce() {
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

            // `start` and "the app is active" come moments apart: the second asks nothing.
            XCTAssertFalse(refresh(hint, server, configuration()), "not again at once")
            clock.advance(seconds: ShakeHint.retryGap - 1)
            XCTAssertFalse(refresh(hint, server, configuration()), "not again within the gap")
            clock.advance(seconds: 1)
        }
        XCTAssertEqual(server.requests.count, 1 + failures.count, "one request for each call that asked")
    }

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
            XCTAssertFalse(hint.refreshIfNeeded(configuration("ck_other")), "for another key too")
        }
        gate.signal()
        wait(for: [stored], timeout: 5)
        server.gate = nil
        XCTAssertEqual(server.requests.count, 1)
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
        clock.advance(seconds: ShakeHint.retryGap)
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
        let path = file()
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"cached\":{\"config\":".utf8).write(to: path)
        let hint = hint(server, file: path)
        XCTAssertNil(hint.config(for: configuration()))
        XCTAssertTrue(hint.isDue(intervalDays: 7))
        XCTAssertTrue(refresh(hint, server, configuration()))
        XCTAssertNotNil(self.hint(server, file: path).config(for: configuration()), "written over")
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
        clock.advance(seconds: ShakeHint.retryGap)
        refresh(relaunched, server, configuration("ck_b"))
        XCTAssertFalse(relaunched.isDue(intervalDays: 7), "another key's config doesn't bring the hint back early")

        clock.advance(days: 2)
        XCTAssertTrue(relaunched.isDue(intervalDays: 7), "8 days later")
        relaunched.markShown()
        clock.advance(days: -3)
        XCTAssertTrue(hint(server, file: path).isDue(intervalDays: 7), "the clock was set back")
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
