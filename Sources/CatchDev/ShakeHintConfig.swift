import Foundation

/// Whether the "Shake to Report" hint shows and how it looks, as the app's team set it in the
/// dashboard (the app's Settings). The SDK reads it from
/// `GET <endpoint>/api/v1/feedback/config`, and keeps the last answer on disk (``ShakeHint``).
struct ShakeHintConfig: Codable, Equatable {
    /// The corner radius of a hint whose config names none, in points.
    static let defaultCornerRadius = 14.0
    /// The radii the config may name. The view also keeps the radius to half its own height.
    static let cornerRadiusRange = 0.0...24.0

    /// `false`: the team turned the hint off in the dashboard, and it never shows.
    var enabled: Bool
    var cornerRadius: Double
    /// `#RRGGBB`, or `nil` for the SDK's own colour, which follows light and dark.
    var backgroundColor: String?
    /// `#RRGGBB`, or `nil` for the SDK's own colour.
    var textColor: String?

    /// The config in the body of a 200 answer:
    ///
    ///     { "shakeHint": { "enabled": true, "cornerRadius": 14,
    ///                      "backgroundColor": "#18181B", "textColor": "#FAFAFA" } }
    ///
    /// `nil` when the body is something else: not JSON, no `shakeHint` object, or no `enabled`
    /// that is `true` or `false`. That is a failed fetch, and the hint stays as it was: a server
    /// that answers 200 with a page of its own must not switch the hint on. What only styles the
    /// hint can't fail it: a radius that is missing, no number or outside
    /// ``cornerRadiusRange`` is the default. The two colours come together or not at all, as the
    /// dashboard saves them: with one that is missing, `null` or not `#RRGGBB`, both are the
    /// SDK's own, so that one colour of the team's never meets one of ours it can't be read on.
    /// Fields the SDK doesn't know are ignored.
    static func parse(_ data: Data) -> ShakeHintConfig? {
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hint = body["shakeHint"] as? [String: Any],
              let enabled = hint["enabled"] as? NSNumber, isBoolean(enabled)
        else { return nil }
        var radius = defaultCornerRadius
        if let number = hint["cornerRadius"] as? NSNumber, !isBoolean(number),
           cornerRadiusRange.contains(number.doubleValue) {
            radius = number.doubleValue
        }
        var colors: (background: String, text: String)?
        if let background = color(hint["backgroundColor"]), let text = color(hint["textColor"]) {
            colors = (background, text)
        }
        return ShakeHintConfig(
            enabled: enabled.boolValue,
            cornerRadius: radius,
            backgroundColor: colors?.background,
            textColor: colors?.text
        )
    }

    /// `value` when it is a `#RRGGBB` string, upper or lower case.
    static func color(_ value: Any?) -> String? {
        guard let text = value as? String, text.utf8.count == 7, text.hasPrefix("#"),
              text.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return nil }
        return text
    }

    /// The red, green and blue of a `#RRGGBB` string, each 0 to 255.
    static func components(of color: String) -> (red: Int, green: Int, blue: Int)? {
        guard let color = Self.color(color), let value = Int(color.dropFirst(), radix: 16) else { return nil }
        return ((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
    }

    /// JSON's `true` and `false` arrive as numbers too. Only they are booleans: `1` is not `true`.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

extension ShakeHintConfig {
    /// A config read back from the file on disk (``ShakeHint``) is checked as the server's answer
    /// is (``parse(_:)``): a file that was damaged, or written by hand, gives the view no radius
    /// outside ``cornerRadiusRange`` and no colour that is not `#RRGGBB`. A radius outside it is
    /// the default, and the two colours come together or not at all.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let radius = try? container.decodeIfPresent(Double.self, forKey: .cornerRadius)
        let background = Self.color(try? container.decodeIfPresent(String.self, forKey: .backgroundColor))
        let text = Self.color(try? container.decodeIfPresent(String.self, forKey: .textColor))
        let both = background != nil && text != nil
        self.init(
            enabled: try container.decode(Bool.self, forKey: .enabled),
            cornerRadius: radius.flatMap { Self.cornerRadiusRange.contains($0) ? $0 : nil } ?? Self.defaultCornerRadius,
            backgroundColor: both ? background : nil,
            textColor: both ? text : nil
        )
    }
}

/// Asks the API for the hint's config. Foundation-only, as ``FeedbackClient`` is.
final class ShakeHintClient {
    /// How long the request may take in all. Nobody waits for it, and a report's quarter of an
    /// hour is for an upload.
    static let timeout: TimeInterval = 15
    /// The largest body read as a config. A real one is under 200 bytes.
    static let maximumBody = 64 * 1024
    /// The longest wait taken from a 429's `retry-after`: a day, which is how often the config
    /// is asked for anyway.
    static let longestRetryAfter: TimeInterval = 24 * 60 * 60

    /// Why there is no config, and how long the server asked to be left alone (a 429's
    /// `retry-after`), if it did.
    struct Failure: Error {
        let reason: Error
        var retryAfter: TimeInterval?
    }

    private let session: URLSession
    private let timeout: TimeInterval

    init(session: URLSession = Transport.session, timeout: TimeInterval = ShakeHintClient.timeout) {
        self.session = session
        self.timeout = timeout
    }

    /// The request, without sending it (for unit tests). It carries the access key and the
    /// SDK's version, and nothing about the device, the app or its user: no body, no query.
    ///
    /// Left alone, `URLSession` names the app, its build and the system in `User-Agent`, and the
    /// device's languages in `Accept-Language`. A report says all of that anyway, when someone
    /// sends one. This request goes out before anyone has, so both are set here to values that
    /// are the same on every device. `X-CatchDev-Internal` is the constant every request of the
    /// SDK has, so that an app which records its own failed requests can leave the SDK's out.
    func makeRequest(configuration: Configuration) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint.appendingPathComponent("api/v1/feedback/config"))
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue(configuration.apiKey, forHTTPHeaderField: "x-access-token")
        request.setValue("1", forHTTPHeaderField: catchDevInternalHeader)
        request.setValue("catchdev-apple/\(SDKInfo.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// One request, never repeated here. `completion` runs on the session's queue.
    func fetch(configuration: Configuration, completion: @escaping (Result<ShakeHintConfig, Failure>) -> Void) {
        let request = makeRequest(configuration: configuration)
        // `start` refuses such an endpoint already. Checked where the request leaves as well,
        // as for a report: the access key never goes out in the clear.
        guard let url = request.url, TransportSecurity.allows(url) else {
            completion(.failure(Failure(reason: CatchDevError.transport(InsecureURLError()))))
            return
        }
        // The answer is read as it arrives, so that a body too large to be a config is refused
        // at its first byte too many, or at its `Content-Length`, and never held in memory.
        let finish: (Data, URLResponse?, Error?) -> Void = { data, response, error in
            if let error {
                completion(.failure(Failure(reason: error)))
                return
            }
            // A redirect is not followed (`RedirectRefusal`): its 3xx is the answer, and fails.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                completion(.failure(Failure(
                    reason: CatchDevError.server(status: status),
                    retryAfter: status == 429 ? RetryAfter.seconds(header, atMost: Self.longestRetryAfter) : nil
                )))
                return
            }
            guard let config = ShakeHintConfig.parse(data) else {
                completion(.failure(Failure(reason: ShakeHintConfigUnreadable())))
                return
            }
            completion(.success(config))
        }
        let task: URLSessionDataTask
        if #available(macOS 12, *) {
            task = session.dataTask(with: request)
            task.delegate = ConfigDownload(done: finish)
        } else {
            // macOS 11, where the package builds for its tests and no app shows a hint: a task
            // has no delegate of its own there, so the size is checked once the body is here.
            task = session.dataTask(with: request) { data, response, error in
                if error == nil, (data?.count ?? 0) > Self.maximumBody {
                    finish(Data(), response, ShakeHintConfigUnreadable())
                } else {
                    finish(data ?? Data(), response, error)
                }
            }
        }
        task.resume()
        // `timeoutInterval` ends a request that makes no progress. A server that sends a byte
        // now and then would keep it open for the session's quarter of an hour, so the whole
        // request ends here. Cancelling one that has ended does nothing.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { task.cancel() }
    }
}

/// The API answered 200 with a body that isn't a hint config, or is too large to be one.
struct ShakeHintConfigUnreadable: Error {}

/// When the hint is next due.
enum ShakeHintSchedule {
    /// Whether the hint may show now. `lastShown` is when it was last seen, on this device,
    /// under any key; `shownThisLaunch` whether it has been since the process started.
    ///
    /// With `intervalDays` of 0 or less it shows once in every launch, and so not again when the
    /// app comes back to the foreground. Otherwise it shows when it never has, or that many days
    /// have passed. A `lastShown` that lies ahead of the clock means the clock was set back: the
    /// interval can't be told then, so the hint shows, and `lastShown` is written again. A clock
    /// that is corrected by moments (``RetryAfter/clockStepMargin``) doesn't count as set back.
    static func isDue(lastShown: Date?, now: Date, intervalDays: Int, shownThisLaunch: Bool) -> Bool {
        guard intervalDays > 0 else { return !shownThisLaunch }
        guard let lastShown else { return true }
        let since = now.timeIntervalSince(lastShown)
        if since < -RetryAfter.clockStepMargin { return true }
        return since >= Double(intervalDays) * 24 * 60 * 60
    }
}

/// The hint's config as the SDK holds it, and when the hint was last shown: one small file in
/// the SDK's folder in Application Support, beside the outbox.
///
/// **The hint shows only with a config that was downloaded.** A first launch asks for it and
/// shows the hint once it is there. With no network and nothing on disk there is no hint. With
/// a config on disk the hint can show at once, and the config is asked for again once it is
/// older than ``refreshAfter``, by ``refreshIfNeeded(_:serverWait:log:)`` (the SDK calls it at
/// `start` and when the app comes back to the foreground).
///
/// **A server that doesn't answer with a config is left alone for an hour** (``waitAfterFailure``),
/// or for as long as its 429 asks, and the file remembers that over launches: an app that is
/// opened a hundred times a day asks a server without the route no more than once an hour.
///
/// **A config belongs to the key and endpoint it was asked with**, like a queued report
/// (``OutboxDestination``): started with another key, the SDK asks again and shows nothing
/// until it has the answer. When the hint was last shown belongs to the device: the hint is for
/// the person holding it.
///
/// A file and not `UserDefaults`, which is an API an app must declare a reason for
/// (`PrivacyInfo.xcprivacy`). The times are in the file, so no file's dates are read either.
///
/// Its own lock; nothing here is called with ``CatchDev``'s held.
final class ShakeHint {
    /// How old a config may be before it is asked for again: a day.
    static let refreshAfter: TimeInterval = 24 * 60 * 60

    /// How long a key and endpoint are left alone after a request that brought no config: an
    /// hour. No network, a 401, a 404 from a server without the route, a 5xx, a body that is no
    /// config. A 429 that asks for longer gets longer (``ShakeHintClient/longestRetryAfter``).
    static let waitAfterFailure: TimeInterval = 60 * 60

    /// How often in one launch the hint may come on screen. It counts as shown only once it was
    /// there to be read (``markShown()``); one that was cut short comes again, but not for ever.
    static let attemptsPerLaunch = 3

    /// What the file holds.
    struct Record: Codable, Equatable {
        struct Cached: Codable, Equatable {
            let destination: OutboxDestination
            let fetchedAt: Date
            let config: ShakeHintConfig
        }

        /// The last request that brought no config.
        struct Refusal: Codable, Equatable {
            let destination: OutboxDestination
            let at: Date
            /// Not asked again before this.
            let until: Date
        }

        var cached: Cached?
        var lastShown: Date?
        var refused: Refusal?
    }

    /// `Application Support/CatchDev/shake-hint.json`: in the SDK's folder, outside the outbox,
    /// whose own folder holds only reports.
    static func defaultFile(fileManager: FileManager = .default) -> URL? {
        FeedbackOutbox.defaultDirectory(fileManager: fileManager)?
            .deletingLastPathComponent().appendingPathComponent("shake-hint.json")
    }

    /// Called once a newer config is stored, on the queue the answer came on.
    var onConfig: (() -> Void)?

    private let file: URL
    private let client: ShakeHintClient
    private let now: () -> Date
    private let fileManager: FileManager
    private let lock = NSLock()
    /// What the file holds, once it was read or written.
    private var loaded: Record?
    /// What changed while the file could not be read (``readLocked()``).
    private var held: Record?
    /// The key and endpoint of the request on its way.
    private var fetching: OutboxDestination?
    /// A call for another key and endpoint that came while a request was on its way.
    private var next: (configuration: Configuration, serverWait: (OutboxDestination) -> Bool, log: (String) -> Void)?
    private var shownThisLaunch = false
    private var attempts = 0

    init(
        file: URL, client: ShakeHintClient = ShakeHintClient(), now: @escaping () -> Date = { Date() },
        fileManager: FileManager = .default
    ) {
        self.file = file
        self.client = client
        self.now = now
        self.fileManager = fileManager
    }

    /// The config downloaded for this key and endpoint, however old. `nil` when there is none.
    func config(for configuration: Configuration) -> ShakeHintConfig? {
        let destination = OutboxDestination(configuration: configuration)
        lock.lock(); defer { lock.unlock() }
        guard let cached = recordLocked().cached, cached.destination == destination else { return nil }
        return cached.config
    }

    /// Ask the API for the config, unless the one on disk is this key's and endpoint's and
    /// younger than ``refreshAfter``, or the last request for them brought none and
    /// ``waitAfterFailure`` hasn't passed. At most one request at a time: a call for another
    /// key and endpoint that comes meanwhile is made when that request ends.
    ///
    /// `serverWait` says whether a 429 asked the SDK to send nothing to this key and endpoint
    /// for now (``FeedbackOutbox/notBefore(_:now:)``). Then this asks nothing either.
    ///
    /// Returns whether a request went out, for tests.
    @discardableResult
    func refreshIfNeeded(
        _ configuration: Configuration,
        serverWait: @escaping (OutboxDestination) -> Bool = { _ in false },
        log: @escaping (String) -> Void = { _ in }
    ) -> Bool {
        let destination = OutboxDestination(configuration: configuration)
        let time = now()
        lock.lock()
        if let fetching {
            // The SDK was started again with another key while the first one's request is out.
            next = fetching == destination ? nil : (configuration, serverWait, log)
            lock.unlock()
            return false
        }
        let record = recordLocked()
        if let cached = record.cached, cached.destination == destination,
           Self.isFresh(fetchedAt: cached.fetchedAt, now: time) {
            lock.unlock()
            return false
        }
        if let refused = record.refused, refused.destination == destination, Self.holds(refused, now: time) {
            lock.unlock()
            return false
        }
        if serverWait(destination) {
            lock.unlock()
            log("shake hint: the server asked for a wait (429) — its config is not asked for now")
            return false
        }
        fetching = destination
        lock.unlock()

        client.fetch(configuration: configuration) { [weak self] result in
            guard let self else { return }
            let ended = self.now()
            self.lock.lock()
            switch result {
            case .success(let config):
                self.changeLocked {
                    $0.cached = Record.Cached(destination: destination, fetchedAt: ended, config: config)
                    $0.refused = nil
                }
            case .failure(let failure):
                let wait = max(Self.waitAfterFailure, failure.retryAfter ?? 0)
                self.changeLocked {
                    $0.refused = Record.Refusal(destination: destination, at: ended, until: ended.addingTimeInterval(wait))
                }
            }
            self.fetching = nil
            let next = self.next
            self.next = nil
            self.lock.unlock()

            switch result {
            case .success(let config):
                log("shake hint: config downloaded (enabled: \(config.enabled))")
                self.onConfig?()
            case .failure(let failure):
                log(
                    "shake hint: its config could not be downloaded (\(CatchDev.logDescription(of: failure.reason)))"
                        + " — not asked for again for an hour, or as long as the server asked"
                )
            }
            if let next {
                self.refreshIfNeeded(next.configuration, serverWait: next.serverWait, log: next.log)
            }
        }
        return true
    }

    /// Whether the hint may come on screen now (``ShakeHintSchedule``), and hasn't come too
    /// often in this launch already (``attemptsPerLaunch``).
    func isDue(intervalDays: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard attempts < Self.attemptsPerLaunch else { return false }
        return ShakeHintSchedule.isDue(
            lastShown: recordLocked().lastShown, now: now(), intervalDays: intervalDays,
            shownThisLaunch: shownThisLaunch
        )
    }

    /// The hint is coming on screen. Not yet shown: it may be cut short before anyone read it.
    func noteAttempt() {
        lock.lock(); defer { lock.unlock() }
        attempts += 1
    }

    /// The hint was on screen long enough to be read.
    func markShown() {
        lock.lock(); defer { lock.unlock() }
        shownThisLaunch = true
        let time = now()
        changeLocked { $0.lastShown = time }
    }

    /// A config fetched at `fetchedAt` needs no refresh yet. One fetched "in the future" was
    /// stored before the clock was set back: its age can't be told, so it is asked for again.
    static func isFresh(fetchedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= -RetryAfter.clockStepMargin && age < refreshAfter
    }

    /// Whether the wait after a request that brought no config still runs. Not when the request
    /// lies ahead of the clock: the clock was set back, and the wait can't be told.
    static func holds(_ refused: Record.Refusal, now: Date) -> Bool {
        now < refused.until && now.timeIntervalSince(refused.at) >= -RetryAfter.clockStepMargin
    }

    // MARK: - The file

    /// What the file holds; `nil` while it can't be read. Read once, then kept: nothing else
    /// writes the file.
    ///
    /// - A file that isn't there is an empty record.
    /// - So is one that isn't a record (damaged): it is written over.
    /// - One that is there and can't be read is neither. Before the first unlock after a restart
    ///   an app can run (a push, a background fetch) and the file is locked. Taken for empty, it
    ///   would be written over, and when the hint was last shown would be lost. So nothing is
    ///   kept from such a read and nothing written: what changes meanwhile is ``held``, and
    ///   joins the file's record at the first read that works.
    private func readLocked() -> Record? {
        if let loaded { return loaded }
        var record = Record()
        do {
            let data = try Data(contentsOf: file)
            record = (try? JSONDecoder().decode(Record.self, from: data)) ?? Record()
        } catch {
            let error = error as NSError
            guard error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError else { return nil }
        }
        if let held {
            record = Self.joined(held, with: record)
            self.held = nil
            writeLocked(record)
        }
        loaded = record
        return record
    }

    private func recordLocked() -> Record {
        readLocked() ?? held ?? Record()
    }

    private func changeLocked(_ change: (inout Record) -> Void) {
        if var record = readLocked() {
            change(&record)
            loaded = record
            writeLocked(record)
        } else {
            var record = held ?? Record()
            change(&record)
            held = record
        }
    }

    /// `held`, what this launch learned while the file was locked, with what the file had: the
    /// later of the two times the hint was shown, and this launch's answer from the server where
    /// there was one.
    private static func joined(_ held: Record, with stored: Record) -> Record {
        var record = stored
        if let shown = held.lastShown { record.lastShown = max(shown, stored.lastShown ?? shown) }
        if held.cached != nil {
            record.cached = held.cached
            record.refused = held.refused
        } else if held.refused != nil {
            record.refused = held.refused
        }
        return record
    }

    /// A write that fails (a full disk, a folder that can't be written) is no error: the record
    /// holds for this launch, and the next one asks for the config again.
    private func writeLocked(_ record: Record) {
        let directory = file.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        // Protected like the outbox's files, and readable while the device is locked again.
        try? data.write(to: file, options: Self.writeOptions)
        // Nothing to carry to another device: the config is downloaded again there.
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// As the outbox writes its files: whole or not at all, and locked until the device was
    /// unlocked once after a restart.
    static let writeOptions = FeedbackOutbox.writeOptions
}

/// Reads one answer to the request for the config as it arrives, ``ShakeHintClient/maximumBody``
/// bytes of it at most. The task holds it until the task ends.
private final class ConfigDownload: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var body = Data()
    private var tooLarge = false
    private var done: ((Data, URLResponse?, Error?) -> Void)?

    init(done: @escaping (Data, URLResponse?, Error?) -> Void) {
        self.done = done
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        // What the server says it will send. Only an answer that is a config is read at all.
        let isConfig = (response as? HTTPURLResponse)?.statusCode == 200
        guard isConfig, response.expectedContentLength <= Int64(ShakeHintClient.maximumBody) else {
            if isConfig { lock.lock(); tooLarge = true; lock.unlock() }
            completionHandler(isConfig ? .cancel : .allow)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !tooLarge else { return }
        // An answer that is no config (a 429, a 500) has a body nobody reads: it is not kept.
        guard (dataTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        guard body.count + data.count <= ShakeHintClient.maximumBody else {
            tooLarge = true
            body = Data()
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let (done, body, tooLarge) = (self.done, self.body, self.tooLarge)
        self.done = nil
        lock.unlock()
        if tooLarge {
            done?(Data(), task.response, ShakeHintConfigUnreadable())
        } else {
            done?(body, task.response, error.map { CatchDevError.transport($0) })
        }
    }
}

extension ShakeHint.Record {
    /// Each part of the file is read on its own: a config that can't be read (one without
    /// `enabled`, say) is as if none had been fetched, and is asked for again, while when the hint
    /// was last seen is kept, so that it doesn't come again before its interval is over.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            cached: (try? container.decodeIfPresent(Cached.self, forKey: .cached)) ?? nil,
            lastShown: (try? container.decodeIfPresent(Date.self, forKey: .lastShown)) ?? nil,
            refused: (try? container.decodeIfPresent(Refusal.self, forKey: .refused)) ?? nil
        )
    }
}
