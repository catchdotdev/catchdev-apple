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
    /// ``cornerRadiusRange`` is the default, a colour that is missing, `null` or not `#RRGGBB`
    /// is the SDK's own. Fields the SDK doesn't know are ignored.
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
        return ShakeHintConfig(
            enabled: enabled.boolValue,
            cornerRadius: radius,
            backgroundColor: color(hint["backgroundColor"]),
            textColor: color(hint["textColor"])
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

/// Asks the API for the hint's config. Foundation-only, as ``FeedbackClient`` is.
final class ShakeHintClient {
    private let session: URLSession

    init(session: URLSession = Transport.session) {
        self.session = session
    }

    /// The request, without sending it (for unit tests). It carries the access key and nothing
    /// about the device, the app or its user: no body, no query. `X-CatchDev-Internal` is the
    /// constant every request of the SDK has, so that an app which records its own failed
    /// requests can leave the SDK's out.
    func makeRequest(configuration: Configuration) -> URLRequest {
        var request = URLRequest(url: configuration.endpoint.appendingPathComponent("api/v1/feedback/config"))
        request.httpMethod = "GET"
        request.setValue(configuration.apiKey, forHTTPHeaderField: "x-access-token")
        request.setValue("1", forHTTPHeaderField: catchDevInternalHeader)
        return request
    }

    /// One request, never repeated here. `completion` runs on the session's queue.
    func fetch(configuration: Configuration, completion: @escaping (Result<ShakeHintConfig, Error>) -> Void) {
        let request = makeRequest(configuration: configuration)
        // `start` refuses such an endpoint already. Checked where the request leaves as well,
        // as for a report: the access key never goes out in the clear.
        guard let url = request.url, TransportSecurity.allows(url) else {
            completion(.failure(CatchDevError.transport(InsecureURLError())))
            return
        }
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(CatchDevError.transport(error)))
                return
            }
            // A redirect is not followed (`RedirectRefusal`): its 3xx is the answer, and fails.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                completion(.failure(TooManyRequests.failure(for: response)))
                return
            }
            guard let config = data.flatMap(ShakeHintConfig.parse) else {
                completion(.failure(ShakeHintConfigUnreadable()))
                return
            }
            completion(.success(config))
        }.resume()
    }
}

/// The API answered 200 with a body that isn't a hint config.
struct ShakeHintConfigUnreadable: Error {}

/// When the hint is next due.
enum ShakeHintSchedule {
    /// Whether the hint may show now. `lastShown` is when it last appeared, on this device,
    /// under any key; `shownThisLaunch` whether it has appeared since the process started.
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

    /// The least time between two requests, whatever the first one's answer. `start` and the
    /// first "the app is active" come within moments of each other: without this, a server that
    /// refuses the request (a 404 from one that has no such route) would be asked twice at
    /// every launch.
    static let retryGap: TimeInterval = 60

    /// What the file holds.
    struct Record: Codable, Equatable {
        struct Cached: Codable, Equatable {
            let destination: OutboxDestination
            let fetchedAt: Date
            let config: ShakeHintConfig
        }

        var cached: Cached?
        var lastShown: Date?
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
    private var loaded: Record?
    private var fetching = false
    private var lastAttempt: Date?
    private var shownThisLaunch = false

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
    /// younger than ``refreshAfter``. At most one request at a time, and none within
    /// ``retryGap`` of the last. A request that fails changes nothing and is not repeated: the
    /// next call (the next launch, the next return to the foreground) asks again.
    ///
    /// `serverWait` says whether a 429 asked the SDK to send nothing to this key and endpoint
    /// for now (``FeedbackOutbox/notBefore(_:now:)``). Then this asks nothing either.
    ///
    /// Returns whether a request went out, for tests.
    @discardableResult
    func refreshIfNeeded(
        _ configuration: Configuration,
        serverWait: (OutboxDestination) -> Bool = { _ in false },
        log: @escaping (String) -> Void = { _ in }
    ) -> Bool {
        let destination = OutboxDestination(configuration: configuration)
        let time = now()
        lock.lock()
        if fetching {
            lock.unlock()
            return false
        }
        if let cached = recordLocked().cached, cached.destination == destination,
           Self.isFresh(fetchedAt: cached.fetchedAt, now: time) {
            lock.unlock()
            return false
        }
        if let lastAttempt, time >= lastAttempt, time.timeIntervalSince(lastAttempt) < Self.retryGap {
            lock.unlock()
            return false
        }
        if serverWait(destination) {
            lock.unlock()
            log("shake hint: the server asked for a wait (429) — its config is not asked for now")
            return false
        }
        fetching = true
        lastAttempt = time
        lock.unlock()

        client.fetch(configuration: configuration) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let config):
                self.lock.lock()
                var record = self.recordLocked()
                record.cached = Record.Cached(destination: destination, fetchedAt: self.now(), config: config)
                self.storeLocked(record)
                self.fetching = false
                self.lock.unlock()
                log("shake hint: config downloaded (enabled: \(config.enabled))")
                self.onConfig?()
            case .failure(let error):
                self.lock.lock()
                self.fetching = false
                self.lock.unlock()
                log(
                    "shake hint: its config could not be downloaded (\(CatchDev.logDescription(of: error)))"
                        + " — asked for again at the next launch or return to the foreground"
                )
            }
        }
        return true
    }

    /// Whether the hint may show now (``ShakeHintSchedule``).
    func isDue(intervalDays: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ShakeHintSchedule.isDue(
            lastShown: recordLocked().lastShown, now: now(), intervalDays: intervalDays,
            shownThisLaunch: shownThisLaunch
        )
    }

    /// The hint has appeared.
    func markShown() {
        lock.lock(); defer { lock.unlock() }
        shownThisLaunch = true
        var record = recordLocked()
        record.lastShown = now()
        storeLocked(record)
    }

    /// A config fetched at `fetchedAt` needs no refresh yet. One fetched "in the future" was
    /// stored before the clock was set back: its age can't be told, so it is asked for again.
    static func isFresh(fetchedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= -RetryAfter.clockStepMargin && age < refreshAfter
    }

    // MARK: - The file

    /// Read once, then kept: nothing else writes the file. One that is missing or unreadable
    /// (damaged, or the device is locked before its first unlock) is an empty record.
    private func recordLocked() -> Record {
        if let loaded { return loaded }
        let record = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
            ?? Record()
        loaded = record
        return record
    }

    /// A write that fails (a full disk) is no error: the record holds for this launch, and the
    /// next one asks for the config again.
    private func storeLocked(_ record: Record) {
        loaded = record
        let directory = file.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        // Protected like the outbox's files, and readable while the device is locked again.
        try? data.write(to: file, options: FeedbackOutbox.writeOptions)
        // Nothing to carry to another device: the config is downloaded again there.
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
