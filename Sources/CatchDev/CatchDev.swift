import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

/// Entry point for the catch.dev user-feedback SDK.
///
/// ```swift
/// import CatchDev
///
/// // In AppDelegate.didFinishLaunching / App init:
/// CatchDev.start(apiKey: "ck_...")        // shake-to-report enabled by default
/// CatchDev.setUser(id: "123", email: "a@b.com")
/// CatchDev.presentReporter()              // or trigger manually from a button
/// ```
///
/// Objective-C: `[CDVCatchDev startWithApiKey:@"ck_..."];`
@objc(CDVCatchDev)
public final class CatchDev: NSObject {

    /// What happened to a submission. A report is `queued` when it is safely on disk but the
    /// network is unavailable — the reporter shows a success-style "we'll send it later"
    /// state for this, never an error, and `onFeedbackSent` stays silent until it is
    /// actually `delivered` by a later flush.
    enum SubmissionOutcome {
        /// The report and every attachment reached the server.
        case delivered(reportId: String)
        /// Safely on disk; nothing reached the server yet.
        case queued(reportId: String)
        /// The report reached the server, but some attachments did not. They stay in the
        /// outbox and the next flush retries them; `onFeedbackSent` waits for that outcome.
        case attachmentsPending(reportId: String)
    }

    /// How one delivery attempt of an outbox entry ended.
    enum DeliveryOutcome {
        /// The report and every attachment reached the server. The entry is gone.
        case delivered(id: String)
        /// The report reached the server but some attachments did not. The entry stays, and
        /// the next flush uploads them and re-POSTs the report under the same `reportId`.
        case attachmentsPending(id: String)
        /// The report reached the server, but its missing attachments ran out of retries, so
        /// the SDK gave up on them. The entry is gone.
        case attachmentsAbandoned(CatchDevAttachmentsNotDelivered)
        /// The server refused the report for good. The entry is gone.
        case rejected(Error)
        /// The report didn't reach the server (offline, 5xx, rate-limited). The entry stays.
        case deferred(Error)
        /// ``reset()`` deleted the entry while it was being delivered. Nothing more is sent for
        /// it, and it gets no `onFeedbackSent`: the host app asked for it to be dropped.
        case purged
    }

    /// When the SDK stops retrying attachments that won't upload.
    ///
    /// **Shared verbatim with the Android SDK — keep the two identical.** Any failed attachment
    /// upload (a 403 from R2, a refused mint, a timeout) keeps the attachment in the outbox, and
    /// every flush retries it. The SDK gives up on an entry's missing attachments only once
    /// BOTH limits are reached:
    ///
    /// - `maxAttempts`: delivery attempts that reached the server (the report POST got a 2xx)
    ///   yet still left attachments missing. Attempts that never reached the server don't
    ///   count, so time spent offline can't use up the retries.
    /// - `maxAge`: time since the user submitted the report (its own `time`).
    ///
    /// Requiring both means neither a short R2 outage nor a burst of flushes (launch, the
    /// reachability callback and the foreground notification can all fire within a second) can
    /// cost a screenshot, and an app that is rarely opened still gets `maxAttempts` real tries.
    struct AttachmentRetryLimits {
        var maxAttempts: Int
        var maxAge: TimeInterval

        static let standard = AttachmentRetryLimits(maxAttempts: 5, maxAge: 7 * 24 * 60 * 60)
    }

    /// How long a flush leaves an entry alone after an attempt that reached the server but left
    /// attachments missing: 60 s after the first such attempt, doubling with each one, at most
    /// 6 h. **Shared verbatim with the Android SDK — keep the two identical.**
    ///
    /// It only spaces the retries out; ``AttachmentRetryLimits`` still decides when to give up.
    /// The wait runs from the last counted attempt (``FeedbackOutbox/lastAttachmentAttempt(reportId:)``),
    /// so a relaunch doesn't reset it. There is no timer: an entry still waiting is skipped by
    /// the flushes (launch, reconnect, foreground) that come before its time, and the first flush
    /// after it retries it. An entry with no counted attempt never waits.
    struct AttachmentRetryBackoff {
        var initialDelay: TimeInterval
        var maxDelay: TimeInterval

        static let standard = AttachmentRetryBackoff(initialDelay: 60, maxDelay: 6 * 60 * 60)

        /// The wait after `attempts` counted attempts: min(initialDelay × 2^(attempts − 1), maxDelay).
        func delay(afterAttempts attempts: Int) -> TimeInterval {
            guard attempts >= 1 else { return 0 }
            // 2^30 × 60 s is centuries, far past any cap, so stopping there keeps the shift safe.
            let doublings = min(attempts - 1, 30)
            return min(initialDelay * Double(1 << doublings), maxDelay)
        }
    }

    /// How long a report may wait in the outbox, counted from when its user submitted it: 30
    /// days. A flush ends by deleting the entries older than this that it could not deliver,
    /// whatever state they are in, and each gets its final `onFeedbackSent`
    /// (``CatchDevReportExpired``). At its end and not its start, so that a report that can
    /// still be delivered is: a flush only runs while the app does, and someone who opens an
    /// app again after five weeks should not lose what they wrote. For the same reason a flush
    /// that couldn't reach the server (offline, 5xx, 429) keeps the old reports queued for the
    /// key and endpoint it runs with, and expires only those bound to another.
    ///
    /// It bounds how long a user's message, email and screenshots stay on the device when they
    /// can't be delivered: a report queued for a key the app no longer starts with would
    /// otherwise wait for good. It is far beyond ``AttachmentRetryLimits``, which give up on
    /// attachments that keep failing after 7 days, so it rarely cuts those retries short: only
    /// for an app opened too seldom to make 5 attempts in 30 days.
    static let maxQueuedAge: TimeInterval = 30 * 24 * 60 * 60

    /// One attachment whose upload failed in this attempt: it stays pending for the next one.
    struct AttachmentFailure {
        let blob: OutboxBlob
        let error: Error
    }

    /// Why a report POST failed. The distinction is what makes the outbox correct: a permanent
    /// rejection drops the entry, a retryable failure keeps it for the next flush. It applies
    /// to the report POST only — an attachment upload is retried whatever its failure.
    enum DeliveryFailure: Error {
        /// The server rejected it for good (bad key, payload too large, …) — retrying is
        /// pointless, so the entry is deleted.
        case permanent(Error)
        /// Offline / transport error, or a server-side 5xx — keep the entry and retry.
        case retryable(Error)

        /// Statuses in the 4xx range that are transient by definition and MUST be retried:
        /// the request was fine, the server just couldn't take it *now*. Classifying these as
        /// permanent would delete a perfectly good report (the ingest routes rate-limit with
        /// 429; a 429 also holds the destination back for its `retry-after`, see `holdBack`).
        /// 407 comes from an intercepting corporate proxy, not from us. Keep this set identical
        /// to the Android SDK's `RETRYABLE_STATUSES`.
        static let retryableClientStatuses: Set<Int> = [407, 408, 425, 429]

        init(_ error: Error) {
            if case CatchDevError.server(let status) = error,
               (400..<500).contains(status),
               !Self.retryableClientStatuses.contains(status) {
                self = .permanent(error)
            } else {
                self = .retryable(error)
            }
        }
    }

    @objc public static let shared = CatchDev()

    /// Number of recent screens kept in the breadcrumb trail.
    static let breadcrumbCapacity = 20

    private let lock = NSLock()
    private let client: FeedbackClient

    /// Uploads attachments (screenshots / recordings / files) straight to R2 via a
    /// backend-minted presigned URL. Stateless, so one instance is shared.
    private let uploader: AttachmentUploader

    /// Durable queue for offline / background delivery. `nil` falls back to in-memory send.
    private let outbox: FeedbackOutbox?
    /// The "Shake to Report" hint's config and when it was last shown. `nil`: no hint, and
    /// nothing is asked of the server for one (unit tests, or no Application Support).
    private let shakeHint: ShakeHint?
    /// Whether to watch connectivity and auto-flush on reconnect (off in unit tests).
    private let reachabilityEnabled: Bool
    /// When to stop retrying attachments that won't upload.
    private let attachmentRetryLimits: AttachmentRetryLimits
    /// How long to wait between those retries.
    private let attachmentRetryBackoff: AttachmentRetryBackoff
    /// How long a report may wait in the outbox (``maxQueuedAge``).
    private let maxQueuedAge: TimeInterval
    /// The SDK's clock for the attachment retries (the backoff and the give-up age) and for the
    /// outbox's age limit. Injectable so tests can move time forward.
    private let now: () -> Date
    /// Where ``warn(_:)`` lines go: `NSLog` in production, captured by tests.
    private let warningLog: (String) -> Void
    /// Where ``log(_:)`` lines go while debug logging is on: `print` in production, captured by
    /// tests.
    private let debugLog: (String) -> Void

    /// Serial queue for the SDK's own outbox work: the whole flush drain, and every read/write a
    /// delivery makes (reading a blob's 25–40 MB back off disk, recording an upload's receipt,
    /// ack-deleting the entry).
    ///
    /// **Its real job is to keep that work in one place.** A `URLSession` completion runs on the
    /// session's delegate queue, which every request the SDK makes shares (``Transport/session``),
    /// so continuing a delivery inline from a network callback would do the SDK's disk IO (and
    /// take the outbox's lock) on the queue the next response is waiting for. Every hop out of a
    /// network callback therefore lands back here first; `deliver`/`uploadBlobs` are written
    /// that way.
    ///
    /// The one thing that deliberately does NOT run here is ``submit``'s initial `enqueue`: it is
    /// synchronous on the caller's thread, because a submission scheduled but not yet written
    /// dies with a process that gets suspended right after Send (see `submit`).
    private let outboxQueue = DispatchQueue(label: "dev.catch.outbox", qos: .utility)

    /// Where `didBecomeActive` is observed. Explicitly NOT the main queue: the foreground
    /// flush touches the outbox, and `queue: nil` would run it on the posting (main) thread.
    private let notificationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()

    private var configuration: Configuration?
    private var user: FeedbackUser?
    private var metadata: [String: String] = [:]
    private var environment: String?
    private var areas: [String] = CatchDev.defaultAreas
    private var breadcrumbs = BreadcrumbTrail(capacity: CatchDev.breadcrumbCapacity)
    private var breadcrumbsEnabled = true
    private var networkCaptureEnabled = false
    private var shakeEnabled = true
    private var shakeHintEnabled = true
    private var shakeHintIntervalDays = 7
    private var contactFieldEnabled = false
    private var screenshotAttachmentEnabled = true
    private var screenRecordingEnabled = false
    private var shakeInstalled = false
    private var trackerInstalled = false
    private var presentingReporter = false
    /// How many times `reset()` has been called: a reporter asked for before the last one, and
    /// not up by then, doesn't open.
    private var resets = 0
    private var feedbackSentHandler: ((Result<String, Error>) -> Void)?
    private var debugLogging = false
    private var isFlushing = false
    private var monitorStarted = false
    private var foregroundObserved = false
    private var pathMonitor: NWPathMonitor?
    // The path monitor's most recent verdict. Defaults to reachable so we never tell an online
    // user they're offline when reachability isn't being monitored / hasn't reported yet.
    private var pathSatisfied = true
    #if canImport(UIKit)
    /// The reporter on screen, if one is: what `reset()` closes. Main thread only.
    private weak var openReporter: ReporterContainer?
    #endif

    private override init() {
        self.client = FeedbackClient()
        self.uploader = AttachmentUploader()
        self.outbox = FeedbackOutbox.defaultDirectory().map { FeedbackOutbox(directory: $0) }
        self.shakeHint = ShakeHint.defaultFile().map { ShakeHint(file: $0) }
        self.reachabilityEnabled = true
        self.attachmentRetryLimits = .standard
        self.attachmentRetryBackoff = .standard
        self.maxQueuedAge = CatchDev.maxQueuedAge
        self.now = { Date() }
        self.warningLog = { CatchDev.warn($0) }
        self.debugLog = { CatchDev.printDebugLine($0) }
        super.init()
        observeShakeHintConfig()
    }

    /// Test seam: inject a client + uploader (e.g. backed by `MockURLProtocol`) and an
    /// optional outbox to drive an instance with its own state for `submit`-level tests.
    /// Reachability monitoring is off by default here. Note `configure()` still wires the
    /// process-wide UIKit singletons (shake/tracker), so UI state is not fully isolated.
    init(
        client: FeedbackClient,
        uploader: AttachmentUploader = AttachmentUploader(),
        outbox: FeedbackOutbox? = nil,
        shakeHint: ShakeHint? = nil,
        monitorReachability: Bool = false,
        attachmentRetryLimits: AttachmentRetryLimits = .standard,
        attachmentRetryBackoff: AttachmentRetryBackoff = .standard,
        maxQueuedAge: TimeInterval = CatchDev.maxQueuedAge,
        now: @escaping () -> Date = { Date() },
        warningLog: @escaping (String) -> Void = { CatchDev.warn($0) },
        debugLog: @escaping (String) -> Void = { CatchDev.printDebugLine($0) }
    ) {
        self.client = client
        self.uploader = uploader
        self.outbox = outbox
        self.shakeHint = shakeHint
        self.reachabilityEnabled = monitorReachability
        self.attachmentRetryLimits = attachmentRetryLimits
        self.attachmentRetryBackoff = attachmentRetryBackoff
        self.maxQueuedAge = maxQueuedAge
        self.now = now
        self.warningLog = warningLog
        self.debugLog = debugLog
        super.init()
        observeShakeHintConfig()
    }

    /// Where the SDK was started to send to, for tests.
    var endpoint: URL? { withLock { $0.configuration?.endpoint } }

    /// A config for the hint has arrived: the hint may be due now.
    private func observeShakeHintConfig() {
        #if canImport(UIKit)
        shakeHint?.onConfig = { [weak self] in self?.scheduleShakeHint() }
        #endif
    }

    // MARK: - Public API

    /// Start the SDK against the production catch.dev API.
    ///
    /// Calling it again with another key switches to that key. A report still waiting in the
    /// outbox is only ever sent with the key and endpoint it was submitted under: it waits for
    /// a `start` with those, and is dropped once it is 30 days old.
    @objc(startWithApiKey:)
    public static func start(apiKey: String) {
        shared.configure(apiKey: apiKey, endpoint: nil)
    }

    /// Start the SDK against a custom API endpoint (self-hosted / staging).
    ///
    /// The endpoint must be an `https` URL. Plain `http` is accepted for a backend on this
    /// device only (`localhost`, `127.0.0.1`, `::1`). With any other endpoint the call logs why
    /// and the SDK is **not started**: the reporter doesn't open and nothing is sent.
    @objc(startWithApiKey:endpoint:)
    public static func start(apiKey: String, endpoint: URL?) {
        shared.configure(apiKey: apiKey, endpoint: endpoint)
    }

    /// Forget the current user and delete every report that is still waiting to be sent. Call
    /// it when the user signs out, so nothing of theirs is left on the device or attached to
    /// the next person's report.
    ///
    /// It clears what was set with ``setUser(id:email:)``, ``setUserEmail(_:)`` and
    /// ``setMetadata(_:)``, the breadcrumb trail and the captured failed network calls, starts a
    /// new session id and a new trace (so reports and requests from before and after can't be
    /// linked by them), and it deletes the outbox. The deleted reports are not sent and get no
    /// ``onFeedbackSent``; a request that is already on the wire may still complete. The SDK
    /// stays started, with the same key, environment and settings.
    ///
    /// It also drops the report the reporter keeps while its user records the screen (the
    /// note, the choices made and the attachments), with the recording: one still running is
    /// stopped and its file deleted, and the reporter does not come back for it. A reporter
    /// that is open closes, on the main thread and without an animation, and nothing in it is
    /// sent. If your app has already put a screen over it (a sign-in, a "signed out" alert), the
    /// reporter stays under that screen, emptied, so that nothing of yours is closed with it. A
    /// reporter still sliding in is emptied the same way once it is in. A reporter that was asked
    /// for before this call and isn't up yet doesn't open, even one asked for in the same turn of
    /// the main thread.
    ///
    /// The outbox and that report are gone before this returns, on the calling thread. Safe from
    /// any thread.
    @objc public static func reset() {
        shared.reset()
    }

    /// Test-only: wipe the durable on-disk outbox so UI tests start from a clean slate.
    /// The outbox lives in Application Support and otherwise persists across app launches
    /// in the same simulator, leaking queued reports between tests.
    @_spi(CatchDevTesting)
    public static func resetPersistenceForTesting() {
        if let dir = FeedbackOutbox.defaultDirectory() {
            try? FileManager.default.removeItem(at: dir)
        }
        // And what the "Shake to Report" hint keeps: its config, and when it was last shown.
        if let file = ShakeHint.defaultFile() {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Attach an end-user identity to subsequent reports. Either value can be `nil`.
    ///
    /// `setUser(id:)` names the user by your own id alone: reports then carry no email address,
    /// unless the user types one in the reporter's Contact email field
    /// (``isContactFieldEnabled``). The email is what lets your team answer the user from the
    /// dashboard. Each call replaces both values: `setUser(id:)` also clears an email set before.
    @objc public static func setUser(id: String?, email: String? = nil) {
        shared.setUser(id: id, email: email)
    }

    /// Set (or clear) just the end user's email — a first-class way to pre-fill the report's
    /// contact address without prompting. Used as the report email whenever the in-reporter
    /// Contact field is hidden or left blank. Preserves any previously set user id.
    @objc public static func setUserEmail(_ email: String?) {
        shared.withLock { state in
            state.user = FeedbackUser(id: state.user?.id, email: email)
        }
    }

    /// Attach arbitrary custom key/values to subsequent reports.
    @objc public static func setMetadata(_ metadata: [String: String]) {
        shared.setMetadata(metadata)
    }

    /// Tag reports with an environment name (e.g. `"production"`, `"staging"`).
    @objc public static func setEnvironment(_ environment: String?) {
        shared.setEnvironment(environment)
    }

    /// The value of a W3C `traceparent` header for a request your app makes now, such as
    /// `00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01`. Send it with the requests your
    /// app makes to its own servers: a report sent from a screen then carries the trace id those
    /// requests carried, and Catch's dashboard links the report to your servers' errors in that
    /// trace.
    ///
    /// The trace is that of the screen that is showing. A new one starts each time the trail of
    /// visited screens adds a screen (only the screens you name, with automatic breadcrumbs off),
    /// except the first after ``start(apiKey:)`` or ``reset()``, and at ``reset()``. A screen is
    /// added a turn of the main queue after it appears, and later for a SwiftUI view that fades in,
    /// so a request made in a screen's first moments carries the trace of the screen before it.
    /// The first screen has none before it: it keeps the trace there was, which its first requests
    /// carried, and so did any your app made before it appeared. The span id is new on every call.
    /// The flags say the trace is sampled (`01`); ``traceparent(sampled:)`` can say it isn't.
    ///
    /// Safe from any thread, and before ``start(apiKey:)``.
    @objc public static func traceparent() -> String {
        traceparent(sampled: true)
    }

    /// ``traceparent()``, with the flags `01` when `sampled` is `true` and `00` when it is `false`:
    /// whether your servers should record this trace.
    ///
    /// Objective-C: `[CDVCatchDev traceparentSampled:NO]`.
    @objc(traceparentSampled:)
    public static func traceparent(sampled: Bool) -> String {
        shared.traceparent(sampled: sampled)
    }

    func traceparent(sampled: Bool) -> String {
        TraceContext.traceparent(traceId: currentTraceId, spanId: TraceContext.newSpanId(), sampled: sampled)
    }

    func setUser(id: String?, email: String?) {
        withLock { $0.user = FeedbackUser(id: id, email: email) }
    }

    func setMetadata(_ metadata: [String: String]) {
        withLock { $0.metadata = metadata }
    }

    func setEnvironment(_ environment: String?) {
        withLock { $0.environment = environment }
    }

    func reset() {
        withLock { state in
            state.resets += 1
            state.user = nil
            state.metadata = [:]
            state.breadcrumbs = BreadcrumbTrail(capacity: CatchDev.breadcrumbCapacity)
        }
        CatchDevNetworkCapture.shared.clear()
        SessionInfo.rotate()
        #if canImport(UIKit)
        // The draft the reporter left behind to record the screen is this user's too, and so is
        // a reporter still on screen.
        ReporterRecordingSession.shared.discard()
        closeReporter()
        #endif
        // Synchronously, for the reason `submit` persists synchronously: a purge that is only
        // scheduled is lost if the process is suspended or killed right after sign-out.
        let removed = outbox?.removeAll() ?? 0
        log("reset(): user, metadata and breadcrumbs cleared; \(removed) queued report(s) deleted")
    }

    /// Whether shaking the device opens the feedback reporter. Defaults to `true`.
    @objc public static var isShakeToReportEnabled: Bool {
        get { shared.withLock { $0.shakeEnabled } }
        set {
            shared.withLock { $0.shakeEnabled = newValue }
            #if canImport(UIKit)
            ShakeDetector.shared.isEnabled = newValue
            shared.shakeHintSettingChanged()
            #endif
        }
    }

    /// Whether the SDK shows the **Shake to Report** hint: a small pill, a phone beside the words
    /// "Shake" and "Report", that slides in at the bottom of the screen for a few seconds, so that people learn they can shake the device to
    /// send a report. It is a notice only: it takes no touches, and a tap where it is goes to
    /// your app under it. Defaults to `true`.
    ///
    /// The hint shows when the app is active, at most once every ``shakeHintIntervalDays``, and
    /// only while ``isShakeToReportEnabled`` is `true`. For 4.7 seconds it is drawn over the
    /// bottom trailing corner of the screen, above a tab bar or a toolbar. It doesn't come while a keyboard,
    /// an alert or a sheet is up, or while a view or a window of your app lies over that corner. Whether it shows at all is also set in the catch.dev
    /// dashboard, in the app's Settings: the SDK downloads that
    /// small config (one `GET`, with the access key and the SDK's version, and nothing about the
    /// device, the app or its user) at `start`, and again once it is a day old. It never shows
    /// before the config has been downloaded once, and never when the dashboard has it off.
    ///
    /// Set it to `false` before ``start(apiKey:)`` and the SDK doesn't ask for the config
    /// either. Set to `false` while the hint is on screen, it takes the hint off.
    @objc public static var isShakeHintEnabled: Bool {
        get { shared.shakeHintIsOn }
        set { shared.shakeHintIsOn = newValue }
    }

    /// ``isShakeHintEnabled``, of this SDK.
    var shakeHintIsOn: Bool {
        get { withLock { $0.shakeHintEnabled } }
        set {
            withLock { $0.shakeHintEnabled = newValue }
            #if canImport(UIKit)
            shakeHintSettingChanged()
            #endif
        }
    }

    /// The least number of days between two showings of the **Shake to Report** hint
    /// (``isShakeHintEnabled``), counted on the device. Defaults to `7`. With `0` the hint shows
    /// once in every launch of the app, and not again when the app comes back to the foreground.
    /// A negative number counts as `0`.
    @objc public static var shakeHintIntervalDays: Int {
        get { shared.withLock { $0.shakeHintIntervalDays } }
        set { shared.withLock { $0.shakeHintIntervalDays = max(0, newValue) } }
    }

    /// The areas offered by the reporter's **Area** picker, in the order shown.
    ///
    /// Defaults to ``defaultAreas``. Set your own to match how your app is actually divided
    /// (`["Checkout", "Search", "Profile", …]`); the picker scrolls, so a long list is fine.
    /// Set an **empty array** to hide the Area field entirely.
    ///
    /// Area stays optional either way — the picker offers a "None" row.
    @objc public static var areas: [String] {
        get { shared.withLock { $0.areas } }
        // Blank entries would render as an unpickable empty row.
        set { shared.withLock { $0.areas = newValue.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } } }
    }

    /// The built-in area list used when the host doesn't set its own.
    @objc public static let defaultAreas = ["Login", "Payments", "Performance", "Other"]

    /// Whether the reporter shows the **Contact email** field. Defaults to `false` — most
    /// apps identify the user via ``setUser(id:email:)`` / ``setUserEmail(_:)`` instead of
    /// asking again. When shown, a non-empty entry overrides the configured user email.
    @objc public static var isContactFieldEnabled: Bool {
        get { shared.withLock { $0.contactFieldEnabled } }
        set { shared.withLock { $0.contactFieldEnabled = newValue } }
    }

    /// Whether a screenshot of the screen that spawned the reporter is automatically attached
    /// (and available to annotate via the Screenshot tool). Defaults to `true`. Disable for
    /// apps that never want an auto-capture — the reporter then opens with no screenshot, and
    /// the user attaches evidence via the File tool instead.
    @objc public static var isScreenshotAttachmentEnabled: Bool {
        get { shared.withLock { $0.screenshotAttachmentEnabled } }
        set { shared.withLock { $0.screenshotAttachmentEnabled = newValue } }
    }

    /// Whether the reporter offers **Record**, a recording of the app's screen (ReplayKit) that
    /// goes with the report. Defaults to `false`: the reporter offers Screenshot and Attach.
    ///
    /// The reporter reads this when it opens, so a change shows the next time it opens. A
    /// recording the user has already started still finishes, and its clip stays with their
    /// report, if the app turns this off meanwhile.
    @objc public static var isScreenRecordingEnabled: Bool {
        get { shared.withLock { $0.screenRecordingEnabled } }
        set { shared.withLock { $0.screenRecordingEnabled = newValue } }
    }

    /// Whether the SDK automatically records a breadcrumb trail of visited screens (sent
    /// inside `meta`). Defaults to `true`. When disabled, the trail holds only the screens you
    /// name with ``setScreen(_:)`` or, in SwiftUI, `catchdevScreen(_:)`.
    ///
    /// A report still names the screen it was sent from, by its title if it has one. If a title
    /// can contain personal data, name that screen: the name you give it is sent instead.
    @objc public static var isAutomaticBreadcrumbsEnabled: Bool {
        get { shared.isAutomaticBreadcrumbsEnabled }
        set { shared.isAutomaticBreadcrumbsEnabled = newValue }
    }

    var isAutomaticBreadcrumbsEnabled: Bool {
        get { withLock { $0.breadcrumbsEnabled } }
        set { withLock { $0.breadcrumbsEnabled = newValue } }
    }

    /// Whether the SDK includes captured FAILED host network calls (non-2xx responses +
    /// transport errors) in the reporter's "Failed network calls" diagnostic. **Off by
    /// default.** The SDK does NOT intercept the host's `URLSession` (that would break
    /// cookies/auth/pinning/uploads); when enabled, the host reports failures via
    /// ``recordFailedRequest(method:url:status:)`` — e.g. from a `URLSession` delegate or an
    /// Alamofire event monitor. Records are redacted to method + host/path + status.
    @objc public static var isNetworkCaptureEnabled: Bool {
        get { shared.withLock { $0.networkCaptureEnabled } }
        set { shared.withLock { $0.networkCaptureEnabled = newValue } }
    }

    /// Report a failed host request for the diagnostic. No-op unless capture is enabled.
    @objc public static func recordFailedRequest(method: String, url: String, status: Int) {
        guard shared.withLock({ $0.networkCaptureEnabled }) else { return }
        CatchDevNetworkCapture.shared.record(method: method, url: url, status: status)
    }

    /// Print SDK diagnostics to the console. Off by default — useful while integrating.
    @objc public static var isDebugLoggingEnabled: Bool {
        get { shared.isDebugLoggingEnabled }
        set { shared.isDebugLoggingEnabled = newValue }
    }

    var isDebugLoggingEnabled: Bool {
        get { withLock { $0.debugLogging } }
        set { withLock { $0.debugLogging = newValue } }
    }

    /// Invoked on the main thread once per submission, with its final outcome. Lets
    /// integrators confirm delivery and instrument analytics. (Swift only.)
    ///
    /// - `.success(id)`: the report and every attachment reached catch.dev; `id` is the
    ///   server's id for the report.
    /// - `.failure(CatchDevAttachmentsNotDelivered)`: the report reached catch.dev (its
    ///   `reportId` is in the error), but some attachments never did: they ran out of retries,
    ///   or the outbox filled up while they waited (`underlyingError` is `CatchDevOutboxFull`),
    ///   or they waited 30 days (`underlyingError` is `CatchDevReportExpired`).
    /// - `.failure(CatchDevOutboxFull)`: the report was still waiting to be sent when the
    ///   outbox filled up, and was dropped to make room for a newer one.
    /// - `.failure(CatchDevReportExpired)`: the report was still waiting to be sent 30 days
    ///   after it was submitted, and was dropped.
    /// - `.failure(CatchDevError)`: the report was not delivered (rejected by the server, or
    ///   the SDK was not started).
    ///
    /// A submission that is still waiting in the outbox — offline, or with attachments still
    /// retrying — has no outcome yet, so the callback fires later, from the flush that
    /// settles it (or from the submission whose room evicts it).
    public static var onFeedbackSent: ((Result<String, Error>) -> Void)? {
        get { shared.onFeedbackSent }
        set { shared.onFeedbackSent = newValue }
    }

    var onFeedbackSent: ((Result<String, Error>) -> Void)? {
        get { withLock { $0.feedbackSentHandler } }
        set {
            // The handler it replaces is let go after the lock: it may hold the last reference to
            // a view controller of the app's, whose `deinit` would run inside it.
            let replaced: ((Result<String, Error>) -> Void)? = withLock { state in
                let old = state.feedbackSentHandler
                state.feedbackSentHandler = newValue
                return old
            }
            withExtendedLifetime(replaced) {}
        }
    }

    // MARK: - Internal

    /// `false` when the endpoint was refused and the SDK is left not started.
    @discardableResult
    func configure(apiKey: String, endpoint: URL?) -> Bool {
        let endpoint = endpoint ?? Configuration.defaultEndpoint
        guard TransportSecurity.allows(endpoint) else {
            // Not started at all, rather than left on the key and endpoint of an earlier
            // `start`: a report meant for this configuration must never go out under another.
            withLock { $0.configuration = nil }
            // Always logged: with debug logging off, an SDK that silently does nothing is the
            // hardest integration mistake to find. Scheme and host only, never the whole URL.
            warn(
                "start(apiKey:endpoint:) was ignored and CatchDev is NOT started: the endpoint must be an "
                    + "https URL (plain http is accepted for localhost, 127.0.0.1 and ::1 only). "
                    + "Got scheme \(endpoint.scheme ?? "none"), host \(endpoint.host ?? "none")."
            )
            return false
        }
        withLock { $0.configuration = Configuration(apiKey: apiKey, endpoint: endpoint) }
        #if canImport(UIKit)
        installShakeDetectorIfNeeded()
        ShakeDetector.shared.isEnabled = withLock { $0.shakeEnabled }
        installViewControllerTrackerIfNeeded()
        observeForegroundIfNeeded()
        // The hint's config, if it is due, and the hint itself, for an app that is active already.
        refreshShakeHintConfig()
        scheduleShakeHint()
        #endif
        startReachabilityMonitorIfNeeded()
        // Deliver anything left over from a previous offline session / launch.
        flushPending()
        return true
    }

    /// Assemble a report from the current context and deliver it.
    ///
    /// **Persist first.** The report AND the raw bytes of every not-yet-uploaded attachment
    /// (`pendingAttachments`) are written to the durable outbox BEFORE any network call, so
    /// an offline period or a crash mid-send can't lose them. Only then does the SDK upload
    /// the attachments and POST the report. The same `reportId` is replayed on the next
    /// flush and the server dedupes on it, so a replay can never duplicate a report.
    ///
    /// Offline, the completion reports `.queued` (a success-style state), not an error. When
    /// the report lands but an attachment upload fails, it reports `.attachmentsPending` and the
    /// attachment stays queued. `onFeedbackSent` fires only with a submission's final outcome.
    ///
    /// **Threading.** The report is assembled AND persisted on the calling thread — see the
    /// "persist first, synchronously" comment below for why the persist may not be deferred to a
    /// queue — and everything after it (uploads, the report POST, and the outbox writes they
    /// drive) runs on ``outboxQueue``. `completion` therefore lands on a background thread;
    /// callers that drive UI from it must hop to main themselves (the reporter does).
    ///
    /// `traceId` is the trace of the screen the report is about: the reporter passes the one that
    /// was current when it opened. `nil` sends none: a reporter that `reset()` emptied is about no
    /// screen, and the trace current by then is the next user's.
    ///
    /// `onPersisted` is called at most once, on the calling thread, as soon as the report and
    /// its attachments are in the outbox and before any network call. From then on the outbox
    /// delivers the submission whether or not anyone waits for `completion`, which is what lets
    /// the reporter let its user go. It is not called when nothing was written to disk (no
    /// outbox, or a full disk): the report is then sent from memory and dies with the process.
    func submit(
        message: String,
        imageData: Data?,
        type: ReportType = .feedback,
        severity: Severity? = nil,
        area: String? = nil,
        contactEmail: String? = nil,
        attachments: [Attachment] = [],
        pendingAttachments: [PendingBlob] = [],
        reportId: String? = nil,
        screenName: String? = nil,
        traceId: String? = nil,
        excludedDiagnostics: Set<DiagnosticID> = [],
        onPersisted: (() -> Void)? = nil,
        completion: @escaping (Result<SubmissionOutcome, Error>) -> Void
    ) {
        let (configuration, user, metadata, environment, breadcrumbs, currentTraceId, networkCapture) =
            withLock { state in
                (state.configuration, state.user, state.metadata, state.environment,
                 state.breadcrumbs.snapshot(), state.breadcrumbs.traceId, state.networkCaptureEnabled)
            }
        guard let configuration else {
            notifyFeedbackSent(.failure(CatchDevError.notStarted))
            completion(.failure(CatchDevError.notStarted))
            return
        }
        var report = FeedbackReport(message: message)
        if let reportId { report.reportId = reportId }
        report.type = type
        report.severity = severity
        report.area = area
        // Contact field (when set) overrides the configured user email.
        let trimmedContact = contactEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        report.email = (trimmedContact?.isEmpty == false) ? trimmedContact : user?.email
        report.userId = user?.id
        report.metadata = metadata
        report.environment = environment
        report.screenName = screenName
        report.breadcrumbs = breadcrumbs
        // The trace of the screen the report is about: the reporter's, taken as it opened.
        report.traceId = traceId
        report.imageData = imageData
        report.applyDeviceContext()

        // Diagnostics the SDK contributes automatically. Session is always included
        // (locked in the UI); the rest are dropped when the user toggled them off.
        report.sessionId = SessionInfo.sessionId
        if networkCapture, !excludedDiagnostics.contains(.network) {
            report.failedRequests = CatchDevNetworkCapture.shared.snapshot()
        }
        if excludedDiagnostics.contains(.screen) {
            report.screenName = nil
            // It leads to the server's errors from that visit: it says as much about where the
            // user was as the screen's name. The breadcrumbs keep theirs.
            report.traceId = nil
        }
        if excludedDiagnostics.contains(.user) { report.userId = nil }
        if excludedDiagnostics.contains(.breadcrumbs) { report.breadcrumbs = [] }
        if excludedDiagnostics.contains(.version) {
            report.appVersion = nil
            report.appBuild = nil
        }
        if excludedDiagnostics.contains(.device) {
            report.device = nil
            report.osVersion = nil
        }

        let reportId = report.reportId

        // At most `AttachmentLimits.maxPerReport` attachments, trimmed BEFORE anything is
        // persisted: an entry never holds, lists or waits for more than the server keeps.
        let (keptRefs, keptBlobs) = fitAttachments(
            refs: attachments, blobs: pendingAttachments, reportId: reportId
        )
        report.attachments = keptRefs

        // 1. PERSIST FIRST — report + every attachment's bytes, before any network call, and
        // SYNCHRONOUSLY, on the caller's thread, before `submit` returns.
        //
        // The persist may NOT be moved onto `outboxQueue`. Tapping Send and immediately
        // backgrounding the app (home gesture, an incoming call, an app switch) is an ordinary
        // gesture, and iOS suspends — and later jetsams — a backgrounded process without running
        // whatever was merely *scheduled*. A deferred enqueue therefore loses the report, the
        // typed message and the recording outright, which is the exact loss the outbox exists to
        // prevent. Blocking the caller for one file write (under the reporter's "Sending report…"
        // overlay) is the price of "after submit returns, this submission survives the process
        // dying". Everything after the persist — uploads, the POST, the outbox writes they drive —
        // runs on `outboxQueue`.
        //
        // Claim the entry BEFORE `enqueue` publishes it. The claim lives in the OUTBOX, so it
        // also stops the caps from evicting the entry we are about to upload. If a flush already
        // owns it, it is durable and in flight — say "queued" rather than sending the same report
        // (and re-uploading its bytes) twice.
        var queuedDurably = false
        var holding = false
        if let outbox {
            guard outbox.hold(reportId) else {
                log("submit: \(reportId) is already being delivered by a flush — queued")
                completion(.success(.queued(reportId: reportId)))
                return
            }
            do {
                // With where it is going: a later `start` with another key or endpoint must not
                // carry this report along.
                let evicted = try outbox.enqueue(
                    report, blobs: keptBlobs,
                    destination: OutboxDestination(configuration: configuration)
                )
                queuedDurably = true
                holding = true
                // Making room cost older reports their place. Each gets its final outcome now,
                // because no flush will ever see it again.
                for eviction in evicted {
                    notifyFeedbackSent(.failure(Self.failure(evictedFrom: eviction)))
                }
            } catch {
                // Persistence failed (disk full): fall back to a best-effort in-memory send —
                // and there is nothing on disk left to claim.
                log("outbox enqueue failed: \(Self.logDescription(of: error))")
                outbox.release(reportId)
            }
        }
        // Only a durably-persisted entry may be reported as "queued" (and kept on failure).
        let durableOutbox = queuedDurably ? outbox : nil
        if queuedDurably { onPersisted?() }

        outboxQueue.async { [weak self] in
            guard let self else { return }

            // Deliver from the DURABLE entry, byte-for-byte the way a flush would: the report
            // and the blob bytes are re-read from disk, so the receipts `markUploaded` writes
            // ("this blob landed") are observable here too. Only when there is no durable entry
            // do we fall back to the in-memory bytes.
            let deliveryReport: FeedbackReport
            let blobs: [OutboxBlob]
            let loadBlob: (OutboxBlob) -> Data?
            if let durableOutbox {
                guard let entry = durableOutbox.entry(reportId: reportId) else {
                    // It was written a moment ago and this submission has held it since, so
                    // only `reset()` can have deleted it. The host app asked for it to be
                    // dropped: don't send it from the copy still in memory.
                    self.endDelivery(of: reportId)
                    completion(.failure(OutboxError.purged))
                    return
                }
                deliveryReport = entry.report
                blobs = entry.blobs
                loadBlob = { blob in durableOutbox.blobData(reportId: reportId, index: blob.index) }
            } else {
                deliveryReport = report
                // Descriptors mirror what `enqueue` would have written (index = position).
                blobs = keptBlobs.enumerated().map { index, blob in
                    OutboxBlob(
                        index: index, kind: blob.kind, contentType: blob.contentType,
                        filename: blob.filename, annotated: blob.annotated, size: blob.data.count
                    )
                }
                loadBlob = { descriptor in
                    keptBlobs.indices.contains(descriptor.index)
                        ? keptBlobs[descriptor.index].data
                        : nil
                }
            }

            // 2/3. DELIVER, then ACK-then-delete (handled inside `deliver`).
            self.deliver(
                report: deliveryReport, blobs: blobs, loadBlob: loadBlob,
                outbox: durableOutbox, configuration: configuration
            ) { [weak self] outcome in
                guard let self else { return }
                if holding { self.endDelivery(of: reportId) }
                switch outcome {
                case .delivered(let id):
                    self.notifyFeedbackSent(.success(id))
                    completion(.success(.delivered(reportId: id)))
                case .attachmentsPending(let id):
                    // The report is on the server; its missing attachments stay in the outbox
                    // for the next flush. No onFeedbackSent yet: that waits for the outcome.
                    completion(.success(.attachmentsPending(reportId: id)))
                case .attachmentsAbandoned(let error):
                    // Only reachable without a durable entry (nothing could retry them).
                    self.notifyFeedbackSent(.failure(error))
                    completion(.failure(error))
                case .rejected(let error):
                    // 4. The server rejected it for good; the entry is already dropped.
                    self.notifyFeedbackSent(.failure(error))
                    completion(.failure(error))
                case .purged:
                    // `reset()` deleted it mid-send. No onFeedbackSent: the host asked for that.
                    completion(.failure(OutboxError.purged))
                case .deferred(let error):
                    // 5. Offline: the entry stays on disk and is delivered on reconnect. Report
                    // it QUEUED (a success state) so the reporter dismisses normally instead of
                    // showing "Couldn't send report"; onFeedbackSent fires when it lands.
                    if queuedDurably {
                        self.log("submit deferred (offline) — queued \(reportId)")
                        completion(.success(.queued(reportId: reportId)))
                    } else {
                        self.notifyFeedbackSent(.failure(error))
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    /// Trim one submission to ``AttachmentLimits/maxPerReport`` attachments, by the Android SDK's
    /// rule: references the caller already uploaded keep their place (they come first on the
    /// wire), and the blobs share the room left, screenshots first. The reporter never offers
    /// more; this catches every other path. Each dropped attachment is logged, even with debug
    /// logging off.
    private func fitAttachments(
        refs: [Attachment], blobs: [PendingBlob], reportId: String
    ) -> (refs: [Attachment], blobs: [PendingBlob]) {
        let keptRefs = Array(refs.prefix(AttachmentLimits.maxPerReport))
        let (keptBlobs, droppedBlobs) = AttachmentLimits.split(
            blobs, limit: AttachmentLimits.maxPerReport - keptRefs.count
        ) { $0.kind == .screenshot }
        for ref in refs.dropFirst(keptRefs.count) {
            warnDroppedOverLimit(reportId: reportId, kind: ref.kind, size: ref.size)
        }
        for blob in droppedBlobs {
            warnDroppedOverLimit(reportId: reportId, kind: blob.kind, size: blob.data.count)
        }
        return (keptRefs, keptBlobs)
    }

    private func warnDroppedOverLimit(reportId: String, kind: AttachmentKind, size: Int) {
        warn(
            "report \(reportId) has more than \(AttachmentLimits.maxPerReport) attachments, the most "
                + "the server keeps: dropped a \(kind.rawValue) attachment (\(size) bytes)"
        )
    }

    /// The final outcome of a report the outbox evicted to stay under its caps: the whole
    /// report is lost (``CatchDevOutboxFull``), or, if it had already reached the server, only
    /// its missing attachments (``CatchDevAttachmentsNotDelivered``, caused by the full outbox).
    static func failure(evictedFrom eviction: OutboxEviction) -> Error {
        failure(dropped: eviction, because: CatchDevOutboxFull(reportId: eviction.reportId))
    }

    /// The same for a report the outbox deleted because it outlived ``maxQueuedAge``
    /// (``CatchDevReportExpired``).
    static func failure(expired eviction: OutboxEviction) -> Error {
        failure(dropped: eviction, because: CatchDevReportExpired(reportId: eviction.reportId))
    }

    private static func failure(dropped eviction: OutboxEviction, because cause: Error) -> Error {
        guard eviction.reportDelivered else { return cause }
        return CatchDevAttachmentsNotDelivered(
            reportId: eviction.reportId, missingCount: eviction.missingAttachments, underlyingError: cause
        )
    }

    /// Deliver one submission: upload every still-pending attachment (persisting each
    /// reference as it lands), then POST the report — even when an upload failed, so the
    /// user's report reaches the dashboard while R2 is broken. The durable entry is removed
    /// only once the server has the report AND every attachment, once it refuses the report
    /// for good, or once the missing attachments run out of retries
    /// (``settleMissingAttachments(report:id:failures:unconfirmed:outbox:)``).
    ///
    /// **A retry relies on the server's dedupe.** The next attempt mints fresh upload URLs for
    /// whatever is still pending (the server never hands URLs back, and a presigned URL expires
    /// after an hour anyway), uploads those bytes, and re-POSTs the report under the same
    /// `reportId`, listing every reference. The server keeps the existing row and the
    /// attachments it already stored, and checks only the references it doesn't have yet.
    ///
    /// **Callers must hold the entry's delivery claim** (``beginDelivery(of:)``) for the whole
    /// call: this reads and rewrites on-disk state that a second, concurrent delivery of the
    /// same entry would race.
    ///
    /// **Never sooner than `retry-after`.** After a 429 the server's wait holds back every
    /// request to the destination, report and upload URLs alike, from every delivery: one that
    /// starts inside it sends nothing and ends `.deferred`, and one that is refused partway stops
    /// there (``holdBack(after:destination:)``). The SDK's outbox keeps the wait on disk, also
    /// for a report sent from memory because it couldn't be written there. A 429 without a usable
    /// `retry-after` records no wait, but still ends its delivery: nothing more is asked of the
    /// server, nothing is counted, and the next flush tries again.
    ///
    /// **Threading.** Call it on ``outboxQueue``. Every continuation that follows a network hop
    /// is dispatched back onto it before it touches the outbox — never inline on the URLSession
    /// completion thread, which belongs to the host.
    private func deliver(
        report: FeedbackReport,
        blobs: [OutboxBlob],
        loadBlob: @escaping (OutboxBlob) -> Data?,
        outbox: FeedbackOutbox?,
        configuration: Configuration,
        completion: @escaping (DeliveryOutcome) -> Void
    ) {
        let destination = OutboxDestination(configuration: configuration)
        uploadBlobs(
            report: report, blobs: blobs, index: 0, failures: [], loadBlob: loadBlob,
            outbox: outbox, configuration: configuration, destination: destination
        ) { [weak self] pass in
            guard let self else { return }
            // `reset()` deletes entries even while they are being delivered. The uploads above
            // then found no bytes to send; stop here, before the report itself goes out.
            if let outbox, !outbox.contains(reportId: report.reportId) {
                completion(.purged)
                return
            }
            // The server asked for no request now: a wait from an earlier 429, or an upload-URL
            // request in this pass answered 429. The report waits with the rest, and nothing of
            // this delivery is counted.
            if pass.rateLimited || self.serverWait(for: destination) != nil {
                self.log("report \(report.reportId) waits: the server answered 429 — not sent")
                completion(.deferred(CatchDevError.server(status: 429)))
                return
            }
            let ready = pass.report
            self.client.send(ready, configuration: configuration) { [weak self] sendResult in
                guard let self else { return }
                // Back onto the outbox queue: deleting the entry is disk IO, and this callback is
                // running on the URLSession's delegate thread.
                self.outboxQueue.async {
                    switch sendResult {
                    case .success(let ack):
                        let id = ack.id.isEmpty ? report.reportId : ack.id
                        // References the server could not find in R2 (its HEAD came back empty
                        // or failed): the upload "succeeded", yet the attachment isn't stored. A
                        // server too old to send the count is taken at its word.
                        let listed = ready.attachments.count
                        let unconfirmed = max(0, listed - (ack.storedAttachments ?? listed))
                        if pass.failures.isEmpty, unconfirmed == 0 {
                            outbox?.remove(reportId: report.reportId) // ack-then-delete
                            completion(.delivered(id: id))
                        } else {
                            completion(self.settleMissingAttachments(
                                report: report, id: id, failures: pass.failures,
                                unconfirmed: unconfirmed, outbox: outbox
                            ))
                        }
                    case .failure(let error):
                        switch DeliveryFailure(self.holdBack(after: error, destination: destination)) {
                        case .permanent(let error):
                            outbox?.remove(reportId: report.reportId)
                            completion(.rejected(error))
                        case .retryable(let error):
                            completion(.deferred(error))
                        }
                    }
                }
            }
        }
    }

    /// What a delivery does with a failed API request. A 429 holds back every request to its
    /// destination for as long as its `retry-after` asked (``FeedbackOutbox/setNotBefore(seconds:for:now:)``),
    /// and goes on as `CatchDevError.server(status: 429)`, the error the host app has always been
    /// given. Any other error is returned as it is. Runs on ``outboxQueue``.
    private func holdBack(after error: Error, destination: OutboxDestination) -> Error {
        guard let refusal = error as? TooManyRequests else { return error }
        if let seconds = refusal.retryAfter, let outbox {
            outbox.setNotBefore(seconds: seconds, for: destination, now: now())
            log("the server answered 429: nothing more is sent to it for \(Int(seconds)) s")
        }
        return CatchDevError.server(status: 429)
    }

    /// When the wait a 429 asked for ends, while it hasn't (``FeedbackOutbox/notBefore(_:now:)``).
    /// Kept by the SDK's own outbox, whichever delivery asks.
    private func serverWait(for destination: OutboxDestination) -> Date? {
        outbox?.notBefore(destination, now: now())
    }

    /// The report reached the server, but attachments did not: `failures` never uploaded, and
    /// `unconfirmed` uploaded references the server could not find. Count the attempt, then
    /// either keep the entry for the next flush or — once both ``AttachmentRetryLimits`` are
    /// reached — give up on those attachments, log it even with debug logging off, and drop
    /// the entry.
    ///
    /// Without a durable entry there is nothing to retry from, so the attempt is final.
    private func settleMissingAttachments(
        report: FeedbackReport,
        id: String,
        failures: [AttachmentFailure],
        unconfirmed: Int,
        outbox: FeedbackOutbox?
    ) -> DeliveryOutcome {
        let missing = failures.count + unconfirmed
        var attempts = 1
        if let outbox {
            attempts = outbox.recordAttachmentAttempt(reportId: report.reportId, at: now())
            // An unreadable `time` counts as old enough, so the attempt limit alone bounds it.
            let age = Timestamp.date(from: report.time).map { now().timeIntervalSince($0) } ?? .infinity
            guard attempts >= attachmentRetryLimits.maxAttempts, age >= attachmentRetryLimits.maxAge else {
                log("report \(id) reached the server; \(missing) attachment(s) still missing after attempt \(attempts) — kept for the next flush")
                return .attachmentsPending(id: id)
            }
            outbox.remove(reportId: report.reportId)
        }
        for failure in failures {
            warn(
                "giving up on attachment \(failure.blob.index) (\(failure.blob.kind.rawValue), "
                    + "\(failure.blob.size) bytes) of report \(id) after \(attempts) failed attempt(s); "
                    + "last error: \(Self.logDescription(of: failure.error))"
            )
        }
        if unconfirmed > 0 {
            warn(
                "giving up on \(unconfirmed) attachment(s) of report \(id) that uploaded but that "
                    + "the server could not find in storage, after \(attempts) attempt(s)"
            )
        }
        return .attachmentsAbandoned(CatchDevAttachmentsNotDelivered(
            reportId: id, missingCount: missing, underlyingError: failures.last?.error
        ))
    }

    /// One pass over an entry's pending blobs: the report carrying every reference that has
    /// landed so far, and the blobs whose upload failed this time.
    struct UploadPass {
        let report: FeedbackReport
        let failures: [AttachmentFailure]
        /// The pass stopped at a 429 (or at a wait one recorded): the report must not be posted
        /// in this delivery either.
        var rateLimited = false
    }

    /// Upload the pending attachment blobs one at a time, appending each returned reference
    /// to the report (and persisting it) as soon as it lands — so a replay never re-uploads
    /// bytes that already reached R2. A failed upload, whatever the failure, is recorded and
    /// the pass moves on to the next blob; the failed blob's bytes stay on disk for the next
    /// attempt.
    ///
    /// Runs on ``outboxQueue`` — including every recursive step, which is why the uploader's
    /// completion hops back onto it before reading the next blob or writing a receipt.
    private func uploadBlobs(
        report: FeedbackReport,
        blobs: [OutboxBlob],
        index: Int,
        failures: [AttachmentFailure],
        loadBlob: @escaping (OutboxBlob) -> Data?,
        outbox: FeedbackOutbox?,
        configuration: Configuration,
        destination: OutboxDestination,
        completion: @escaping (UploadPass) -> Void
    ) {
        guard index < blobs.count else {
            completion(UploadPass(report: report, failures: failures))
            return
        }
        // A 429 asked for a wait (here, or in another delivery under way): ask the server for
        // nothing. The blobs left stay pending for the first flush after the wait.
        if serverWait(for: destination) != nil {
            let waiting = blobs[index...].map { AttachmentFailure(blob: $0, error: CatchDevError.server(status: 429)) }
            completion(UploadPass(report: report, failures: failures + waiting, rateLimited: true))
            return
        }
        let blob = blobs[index]
        guard let data = loadBlob(blob) else {
            // The bytes we were told are still pending are gone or unreadable. "Gone" may only
            // be read as "already uploaded" with PROOF: a receipt for this exact blob index.
            // Without one it is an ordinary failed blob — it stays pending, and the entry
            // cannot complete (or be ack-deleted) without it.
            var next = report
            var failed = failures
            if let receipt = outbox?.uploadedAttachment(reportId: report.reportId, index: blob.index) {
                if !next.attachments.contains(receipt) { next.attachments.append(receipt) }
            } else {
                log("blob \(blob.index) of \(report.reportId) is unreadable with no receipt — kept for retry")
                failed.append(AttachmentFailure(
                    blob: blob, error: CatchDevError.transport(OutboxError.blobMissing)
                ))
            }
            uploadBlobs(
                report: next, blobs: blobs, index: index + 1, failures: failed, loadBlob: loadBlob,
                outbox: outbox, configuration: configuration, destination: destination,
                completion: completion
            )
            return
        }
        // Empty: the server refuses an upload URL for 0 bytes, so asking would fail on every
        // flush for a week before the retry limits gave up. The reporter refuses an empty file
        // or recording, but a report queued by 0.1.5 or older can hold one. Drop it, say so
        // once (it goes from the entry too), and send the report without it.
        if data.isEmpty {
            outbox?.removeBlob(reportId: report.reportId, index: blob.index)
            warn(
                "dropped attachment \(blob.index) (\(blob.kind.rawValue)) of report \(report.reportId): "
                    + "it is empty, and the server takes no empty upload"
            )
            uploadBlobs(
                report: report, blobs: blobs, index: index + 1, failures: failures, loadBlob: loadBlob,
                outbox: outbox, configuration: configuration, destination: destination,
                completion: completion
            )
            return
        }
        uploader.upload(
            data: data, kind: blob.kind, contentType: blob.contentType,
            filename: blob.filename, annotated: blob.annotated, configuration: configuration
        ) { [weak self] result in
            guard let self else { return }
            // Hop back to the outbox queue BEFORE touching the outbox: this callback is on the
            // URLSession's delegate queue, and what follows writes a receipt / deletes bytes /
            // reads the next 25–40 MB blob. The SDK does its disk work on its own queue.
            self.outboxQueue.async {
                switch result {
                case .failure(let error):
                    // Kept for the next attempt, whatever the failure — a 4xx included. R2
                    // answering 403 (a bucket that is misconfigured or not enabled) is exactly the
                    // outage this retry exists for: treating it as permanent turned every R2
                    // problem into silent screenshot loss. `AttachmentRetryLimits` bounds it.
                    let rateLimited = error is TooManyRequests
                    let error = self.holdBack(after: error, destination: destination)
                    self.log(
                        "attachment \(blob.index) of \(report.reportId) failed to upload "
                            + "(\(Self.logDescription(of: error))) — kept for retry"
                    )
                    // A 429, with or without a usable retry-after: stop asking the server now.
                    // This blob and the ones left stay pending, and the report waits with them
                    // for the next flush.
                    if rateLimited {
                        let waiting = blobs[index...].map { AttachmentFailure(blob: $0, error: error) }
                        completion(UploadPass(report: report, failures: failures + waiting, rateLimited: true))
                        return
                    }
                    self.uploadBlobs(
                        report: report, blobs: blobs, index: index + 1,
                        failures: failures + [AttachmentFailure(blob: blob, error: error)],
                        loadBlob: loadBlob, outbox: outbox, configuration: configuration,
                        destination: destination, completion: completion
                    )
                case .success(let attachment):
                    outbox?.markUploaded(
                        reportId: report.reportId, blobIndex: blob.index, attachment: attachment
                    )
                    var next = report
                    next.attachments.append(attachment)
                    self.uploadBlobs(
                        report: next, blobs: blobs, index: index + 1, failures: failures,
                        loadBlob: loadBlob, outbox: outbox, configuration: configuration,
                        destination: destination, completion: completion
                    )
                }
            }
        }
    }

    /// Drain the outbox, oldest first, delivering each queued entry (uploading any
    /// attachment bytes it still carries, then posting the report). Delivered and
    /// permanently-rejected entries are removed; an entry whose report landed but whose
    /// attachments didn't stays for the next flush, and the drain moves on (and skips it while
    /// its ``AttachmentRetryBackoff`` runs); on a transport failure (still offline) it stops and
    /// leaves the rest queued.
    ///
    /// Two latches keep this correct: `isFlushing` serializes flush-vs-flush (launch,
    /// reconnect, foreground can all fire at once), and the per-entry delivery claim
    /// (``beginDelivery(of:)``, which is the outbox's own `hold`) serializes flush-vs-`submit`
    /// — a report is in the outbox while its own `submit` is still uploading it, and
    /// delivering it again from here would double-send it.
    ///
    /// **Only the entries queued for this configuration are delivered.** The SDK can be started
    /// again with another key or endpoint (another account, another environment, another person
    /// on a shared device), and a queued report must not follow it there. Each entry records
    /// where it is going (``OutboxDestination``); one that is going somewhere else is left
    /// queued for a `start` with its own key and endpoint. When the pass is over, whatever is
    /// still queued and older than ``maxQueuedAge`` is dropped, so one that never gets that
    /// `start` doesn't wait for good.
    ///
    /// **Threading.** Called from `didFinishLaunching` (via `configure`), from the reachability
    /// monitor, and on every foreground — so the whole drain runs on ``outboxQueue``, never on
    /// the caller's thread.
    func flushPending() {
        guard let outbox else { return }
        let configuration = withLock { $0.configuration }
        guard let configuration else { return }
        let shouldFlush = withLock { state -> Bool in
            if state.isFlushing { return false }
            state.isFlushing = true
            return true
        }
        guard shouldFlush else { return }
        outboxQueue.async { [weak self] in
            guard let self else { return }
            let destination = OutboxDestination(configuration: configuration)
            // Entries from SDK 0.1.3 or older say nowhere they are going. This configuration
            // takes them, once (see `adoptEntriesWithoutDestination`).
            let adopted = outbox.adoptEntriesWithoutDestination(destination)
            if adopted > 0 {
                self.log(
                    "flush: \(adopted) report(s) queued by an older SDK version now belong to this "
                        + "key and endpoint"
                )
            }
            // IDs only — `pending()` would read every queued entry's screenshot into memory
            // just to build a work list. Each entry is re-read from disk immediately before it
            // is delivered anyway, because delivering the entries ahead of it takes seconds
            // during which an in-flight submit can advance it (record a receipt, drop a blob's
            // bytes) or finish it outright.
            self.flushNext(
                outbox.pendingReportIds(), index: 0, configuration: configuration,
                destination: destination, outbox: outbox
            )
        }
    }

    /// Delete the entries that outlived ``maxQueuedAge`` and give each its final outcome. Never
    /// silent: one line per report, even with debug logging off. Runs on ``outboxQueue``.
    private func dropExpiredEntries(from outbox: FeedbackOutbox, sparing: OutboxDestination? = nil) {
        let days = Int(maxQueuedAge / (24 * 60 * 60))
        for expired in outbox.removeExpired(now: now(), maxAge: maxQueuedAge, sparing: sparing) {
            warn(
                expired.reportDelivered
                    ? "gave up on the attachments of report \(expired.reportId): not uploaded \(days) days "
                        + "after it was submitted (the report itself was delivered)"
                    : "dropped report \(expired.reportId): not delivered \(days) days after it was submitted"
            )
            notifyFeedbackSent(.failure(Self.failure(expired: expired)))
        }
    }

    /// Runs on ``outboxQueue`` (it reads the entry off disk); the network hops it kicks off
    /// call back on their own threads and re-enter via `advance`, which hops back.
    private func flushNext(
        _ reportIds: [String],
        index: Int,
        configuration: Configuration,
        destination: OutboxDestination,
        outbox: FeedbackOutbox
    ) {
        guard index < reportIds.count else {
            finishFlush(outbox: outbox)
            return
        }
        let reportId = reportIds[index]
        let advance = { [weak self] in
            guard let self else { return }
            self.outboxQueue.async {
                self.flushNext(
                    reportIds, index: index + 1, configuration: configuration,
                    destination: destination, outbox: outbox
                )
            }
        }

        // Its report already landed but attachments keep failing, and its backoff hasn't run out:
        // skip it rather than stop on it, so it never holds back the entries queued behind it.
        if let retryAt = nextAttachmentRetry(of: reportId), now() < retryAt {
            log("flush: \(reportId) retries its attachments after \(retryAt) — skipped")
            advance()
            return
        }
        // `submit` is delivering this entry right now — leave it alone.
        guard beginDelivery(of: reportId) else {
            log("flush: \(reportId) is already being delivered — skipped")
            advance()
            return
        }
        // Queued for another key or endpoint: not ours to send. Read under the claim, from the
        // entry as it is on disk now, because the same report can be submitted again (and so
        // re-addressed) between the listing above and this moment.
        guard outbox.destination(reportId: reportId) == destination else {
            endDelivery(of: reportId)
            log("flush: \(reportId) was queued for another key or endpoint — left queued")
            advance()
            return
        }
        // An entry queued by an SDK version without the attachment limit can list more than the
        // server keeps; trim it now, or the extra attachments are retried until the give-up.
        for blob in outbox.trimAttachments(reportId: reportId) {
            warnDroppedOverLimit(reportId: reportId, kind: blob.kind, size: blob.size)
        }
        // Re-read from disk: since the snapshot, the entry may have been delivered, evicted,
        // or had attachment references appended by the submit that owns it.
        guard let entry = outbox.entry(reportId: reportId) else {
            endDelivery(of: reportId)
            advance()
            return
        }
        deliver(
            report: entry.report,
            blobs: entry.blobs,
            loadBlob: { blob in outbox.blobData(reportId: reportId, index: blob.index) },
            outbox: outbox,
            configuration: configuration
        ) { [weak self] outcome in
            guard let self else { return }
            self.endDelivery(of: reportId)
            switch outcome {
            case .delivered(let id):
                self.notifyFeedbackSent(.success(id))
                advance()
            case .attachmentsPending:
                // The server took the report, so it is reachable: keep draining. This entry's
                // missing attachments wait for the next flush.
                advance()
            case .attachmentsAbandoned(let error):
                self.notifyFeedbackSent(.failure(error)) // the entry is already dropped
                advance()
            case .rejected(let error):
                self.notifyFeedbackSent(.failure(error)) // the entry is already dropped
                advance()
            case .purged:
                advance() // `reset()` emptied the outbox; the rest of the list is gone too
            case .deferred:
                // Still offline, or the server asked for a wait (a 429) — stop and keep this and
                // the remaining entries queued, however old: the server wasn't reached, so nothing
                // says they can't be delivered.
                self.outboxQueue.async { self.finishFlush(outbox: outbox, sparing: destination) }
            }
        }
    }

    /// The end of a flush, however it ended: the list ran out, or the server could not be
    /// reached. Whatever is still queued and older than ``maxQueuedAge`` is dropped now, except,
    /// when the server could not be reached, what is queued for `sparing` (the flush's own
    /// destination). Runs on ``outboxQueue``.
    private func finishFlush(outbox: FeedbackOutbox, sparing: OutboxDestination? = nil) {
        dropExpiredEntries(from: outbox, sparing: sparing)
        withLock { $0.isFlushing = false }
    }

    /// When a flush may next retry the attachments of an entry whose report already reached the
    /// server: its last counted attempt plus ``AttachmentRetryBackoff``. `nil` when nothing holds
    /// it back, as for an entry with no counted attempt.
    func nextAttachmentRetry(of reportId: String) -> Date? {
        guard let outbox else { return nil }
        let attempts = outbox.attachmentAttempts(reportId: reportId)
        guard attempts >= 1, let last = outbox.lastAttachmentAttempt(reportId: reportId) else { return nil }
        return last.addingTimeInterval(attachmentRetryBackoff.delay(afterAttempts: attempts))
    }

    /// Claim exclusive delivery of one outbox entry; `false` means another path already holds
    /// it and the caller must not deliver it.
    ///
    /// The entry is on disk from BEFORE the first network call until the ack, which makes it
    /// visible to `submit`'s own delivery *and* to every flush trigger (launch, reconnect,
    /// foreground). Without this claim the two deliver the same entry concurrently: the bytes
    /// are uploaded twice, `onFeedbackSent` fires twice for one report, and — worst — the
    /// loser POSTs its stale copy of the report and then ack-deletes the entry holding the
    /// winner's attachment references, losing the evidence for good. `isFlushing` cannot cover
    /// this; it only latches flush-vs-flush.
    ///
    /// The claim itself lives in ``FeedbackOutbox`` (`hold`/`release`), not here, because the
    /// outbox is what *deletes* entries: a cap eviction firing mid-delivery would otherwise
    /// delete the folder whose blobs a deliverer is uploading — the very loss this claim
    /// exists to prevent. An SDK-side set could not be seen by `enforceCapacity`.
    private func beginDelivery(of reportId: String) -> Bool {
        outbox?.hold(reportId) ?? true
    }

    private func endDelivery(of reportId: String) {
        outbox?.release(reportId)
    }

    private func startReachabilityMonitorIfNeeded() {
        guard reachabilityEnabled, outbox != nil else { return }
        let shouldStart = withLock { state -> Bool in
            if state.monitorStarted { return true }
            state.monitorStarted = true
            return false
        }
        guard !shouldStart else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            self?.withLock { $0.pathSatisfied = satisfied }
            if satisfied { self?.flushPending() }
        }
        monitor.start(queue: DispatchQueue(label: "dev.catch.reachability"))
        withLock { $0.pathMonitor = monitor }
    }

    /// Whether a flush is draining the outbox right now. A `flushPending()` call made while one
    /// is still running is ignored, so tests wait for this to clear before flushing again.
    var isFlushInProgress: Bool { withLock { $0.isFlushing } }

    /// Whether the device currently has no satisfied network path, per the outbox's reachability
    /// monitor. Used by the reporter to tell "you're offline" apart from "the server was briefly
    /// unreachable" on the queued overlay. Defaults to `false` (online) when reachability isn't
    /// monitored, so an online user is never told they're offline.
    func isCurrentlyOffline() -> Bool {
        withLock { !$0.pathSatisfied }
    }

    /// Append a visited screen to the breadcrumb trail, which begins with ``start(apiKey:)``. With
    /// automatic breadcrumbs disabled, only one whose name the app has `given`. Thread-safe; the screen
    /// name is resolved by the caller (UIKit) so no UIKit work happens inside the lock.
    func recordBreadcrumb(screen: String, of viewController: AnyObject? = nil, given: AnyObject? = nil) {
        let crumb = Breadcrumb(
            screen: FeedbackReport.capped(screen, to: Breadcrumb.maxScreenLength), time: Timestamp.now()
        )
        // Held until the lock is let go, so that no `deinit` of the app's runs inside it.
        var held: [AnyObject] = []
        withLock { state in
            held = state.breadcrumbs.newest
            guard state.configuration != nil, state.breadcrumbsEnabled || given != nil else { return }
            state.breadcrumbs.record(crumb, of: viewController, given: given)
        }
        withExtendedLifetime(held) {}
    }

    /// The configured end-user id, for the reporter's "User ID" diagnostic row.
    var currentUserId: String? { withLock { $0.user?.id } }

    /// Number of breadcrumbs currently in the trail, for the diagnostics summary.
    var breadcrumbCount: Int { withLock { $0.breadcrumbs.snapshot().count } }

    /// The names of the screens in the trail, oldest first, for tests.
    var breadcrumbScreens: [String] { withLock { $0.breadcrumbs.snapshot() }.map(\.screen) }

    /// The trace of the screen that is showing (``traceparent()``).
    var currentTraceId: String { withLock { $0.breadcrumbs.traceId } }

    /// The trail itself, oldest first, for tests.
    var trailSnapshot: [Breadcrumb] { withLock { $0.breadcrumbs.snapshot() } }

    private func notifyFeedbackSent(_ result: Result<String, Error>) {
        guard let handler = withLock({ $0.feedbackSentHandler }) else { return }
        DispatchQueue.main.async { handler(result) }
    }

    func log(_ message: @autoclosure () -> String) {
        guard withLock({ $0.debugLogging }) else { return }
        debugLog(message())
    }

    static func printDebugLine(_ message: String) {
        print("[CatchDev] \(message)")
    }

    /// Logged whether or not debug logging is on. Reserved for what must never happen silently:
    /// the SDK giving up on something the user submitted, or refusing to start.
    func warn(_ message: String) {
        warningLog(message)
    }

    static func warn(_ message: String) {
        NSLog("[CatchDev] %@", message)
    }

    /// How an error is written into a log line: what kind it is and its code, and the host it
    /// was talking to. **Never interpolate an error into a log line directly.** Its description
    /// carries the URL of the request that failed, and for an attachment upload that URL is
    /// the presigned one, signature and all; a file error carries a path.
    static func logDescription(of error: Error) -> String {
        switch error {
        case CatchDevError.notStarted:
            return "not started"
        case CatchDevError.server(let status):
            return "HTTP \(status)"
        case is TooManyRequests:
            return "HTTP 429"
        case CatchDevError.transport(let underlying):
            return logDescription(of: underlying)
        case is InsecureURLError:
            return "refused: not an https URL"
        case let error as OutboxError:
            return "\(error)" // one of ours: a bare case name
        default:
            let error = error as NSError
            let host = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host
            return "\(error.domain) \(error.code)" + (host.map { " (\($0))" } ?? "")
        }
    }

    @discardableResult
    private func withLock<T>(_ body: (CatchDev) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    // MARK: - UI (iOS only)

    #if canImport(UIKit)
    /// Open the feedback reporter manually (e.g. from a "Send feedback" button).
    /// Safe to call from any thread — capture and presentation happen on the main thread.
    ///
    /// The screenshot is taken once the screen has shown two more frames, so that it shows what your
    /// app has just changed: a masked view that it hid, removed or moved as it called this is then
    /// where its block is. While a masked view moves, it is taken once every masked view has stayed
    /// where it is for a quarter of a second, a second at most.
    ///
    /// Ignored while the user is recording the screen for a report, as a shake is: the
    /// recording's Stop control brings the reporter back, with the recording.
    @objc public static func presentReporter() {
        shared.presentReporter()
    }

    /// Name the screen that is showing now, in feedback reports and in the trail of visited
    /// screens. Call it when the screen has appeared, in `viewDidAppear`: before that, the screen
    /// that is showing is the one your user is leaving.
    ///
    /// The name belongs to that screen, the view controller. It is kept while the user goes
    /// elsewhere and comes back, until you set another. `nil`, or nothing but whitespace, goes back
    /// to the automatic name. Names longer than 200 characters are cut.
    ///
    /// In SwiftUI, use `catchdevScreen(_:)`, which knows the screen its view is on. Of a name set
    /// here and one set there for the same screen, the last one counts.
    ///
    /// Safe from any thread (off the main thread, it names the screen showing when the main thread
    /// gets to it) and before ``start(apiKey:)``. With no screen showing it does nothing.
    @objc public static func setScreen(_ name: String?) {
        if Thread.isMainThread {
            shared.setScreen(name)
        } else {
            DispatchQueue.main.async { shared.setScreen(name) }
        }
    }

    /// Hide `view` in the screenshot the reporter takes. The screenshot gets an opaque block where
    /// the view is drawn, before your user or the annotate screen sees it, and the user can't take
    /// the block away. Use it for what must not leave the app in a report: messages, an account
    /// number, a card.
    ///
    /// The block covers the view, wherever it is in the window, and what it draws outside its
    /// bounds: its subviews, a picture larger than an image view, the path of a shape layer, and
    /// shadows. It follows the view while an animation, a push, a pop or a sheet moves it, resizes
    /// it or fades it out. The screen can show a view that moves some frames behind where it is, so
    /// while a masked view moves, the reporter waits to take its screenshot until every masked view
    /// has stayed where it is for a quarter of a second, and a second at most. The block covers
    /// wherever the view was in that time. A view that isn't drawn gets none: one that is hidden or fully
    /// transparent, or in a view that is. The screenshot is of the key window, so a view in another
    /// window isn't in it. What a particle emitter or a replicator layer draws outside the view
    /// isn't covered: mask a view around it that clips to its bounds. Screen recordings aren't
    /// masked.
    ///
    /// The block hides pixels only. A report names its screen, and the screens before it, by their
    /// titles: name a screen whose title shows what you mask with ``setScreen(_:)`` or
    /// ``CatchDevScreenNaming``. A copy of the view, such as a snapshot that a transition makes, is
    /// another view, and isn't masked. While `UIView.transition` hides or removes the view, the
    /// transition goes on showing it, with no block: mask the view the transition runs on as well.
    ///
    /// The view is held weakly, so a view that is deallocated needs no ``unmask(_:)``. In SwiftUI,
    /// use `catchdevMask(_:)`. Call it on the main thread, as everything else with a view. From
    /// another thread it masks the view at once all the same, and says so in the debug log
    /// (``isDebugLoggingEnabled``).
    @preconcurrency @MainActor
    @objc(maskView:) public static func mask(_ view: UIView) {
        if !Thread.isMainThread {
            shared.log("mask(_:) called off the main thread — masked all the same. Call it on the main thread.")
        }
        ScreenshotMask.add(view)
    }

    /// Show `view` in screenshots again after ``mask(_:)``. A view inside one that is still masked
    /// stays under that one's block. Call it on the main thread. From another thread it unmasks the
    /// view at once all the same, and says so in the debug log.
    @preconcurrency @MainActor
    @objc(unmaskView:) public static func unmask(_ view: UIView) {
        if !Thread.isMainThread {
            shared.log("unmask(_:) called off the main thread — unmasked all the same. Call it on the main thread.")
        }
        ScreenshotMask.remove(view)
    }

    private func setScreen(_ name: String?) {
        guard let screen = UIApplication.cdv_showingScreen() else {
            log("setScreen(): no screen is showing — ignored.")
            return
        }
        ScreenName.give(name, to: screen)
        let given = ScreenName.given(to: screen)
        let name = ScreenName.resolve(screen)
        toTrail { self.recordBreadcrumb(screen: name, of: screen, given: given) }
    }

    /// A `catchdevScreen` came, went or has a new name, so the screen that is showing may be called
    /// something else now. It is looked at a turn later: an outer one and an inner one that come
    /// together do so one after the other, and only the inner one counts. One that is gone, or has no
    /// name any more, has nothing to wait for.
    func screenNameChanged(by marker: ScreenMarker) {
        toTrail(when: { marker.window == nil || marker.given == nil || marker.isSeen }) {
            guard let screen = UIApplication.cdv_showingScreen() else { return }
            if let transition = screen.transitionCoordinator {
                // A screen on its way in is added once it is there: the user may be halfway through
                // a swipe back, and change their mind.
                transition.animate(alongsideTransition: nil) { _ in self.screenNameChanged(by: marker) }
            } else if ScreenName.given(to: screen) != nil {
                self.visit(screen)
            }
        }
    }

    /// A view controller appeared. By the next turn the app's own `viewDidAppear` has run: a name
    /// that it sets there is this screen's, and not one more screen.
    private func viewControllerAppeared(_ viewController: UIViewController) {
        // A hint that is up keeps clear of the new screen's bars, or goes with the old root.
        ShakeHintPresenter.shared.windowChanged()
        let isSwiftUIs = (viewController as? SwiftUIHost)?.cdv_isSwiftUIs == true
        toTrail(when: { !isSwiftUIs || viewController.viewIfLoaded?.window == nil || viewController.cdv_isVisible }) {
            if ViewControllerTracker.isScreen(viewController) {
                self.visit(viewController)
            } else if viewController.parent is UIPageViewController, let screen = UIApplication.cdv_showingScreen(),
                      ScreenName.given(to: screen) != nil {
                // A page of a carousel isn't a screen, but it can have a name for the one it is in. UIKit
                // has the page in the window ahead of time, so nothing else tells when the user turns to it.
                self.visit(screen)
            }
        }
    }

    private func visit(_ screen: UIViewController) {
        // Resolve the name (UIKit, main thread) BEFORE entering the lock.
        let given = ScreenName.given(to: screen)
        recordBreadcrumb(screen: ScreenName.resolve(screen), of: screen, given: given)
    }

    /// Everything that adds a screen to the trail does it here, one turn of the main queue later,
    /// and so in the order in which it happened. Not when `reset()` has been called meanwhile: the
    /// trail it emptied is the previous user's.
    ///
    /// What SwiftUI fades in is transparent until its animation is over, and then nothing tells. The
    /// same goes for what it moves in. So this looks again until `isSeen`. What can't be seen after two
    /// seconds is there for later, such as a tab that the app keeps behind the others.
    private func toTrail(when isSeen: @escaping () -> Bool = { true }, _ add: @escaping () -> Void) {
        let session = SessionInfo.sessionId
        func look(_ looksLeft: Int) {
            guard SessionInfo.sessionId == session else { return }
            guard !isSeen(), looksLeft > 0 else { return add() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { look(looksLeft - 1) }
        }
        DispatchQueue.main.async { look(20) }
    }

    /// For `reset()`: close the reporter if one is open, on the main thread (at once when called
    /// there). What it holds goes, unsent.
    ///
    /// Never at the cost of the host's own screens. Closing a presented view controller takes
    /// everything over it along, so the reporter is closed only when nothing but its own screens
    /// is on top of it. When the host has put something there (its sign-in, a "signed out"
    /// alert), the reporter is emptied in place instead, under it. A reporter already on its way
    /// out is left to go, and one still sliding in is emptied once it is in.
    ///
    /// The close isn't animated, so it is over at once. UIKit can still list the reporter as the
    /// presented view controller for a moment while it goes (`isBeingDismissed`): a host that
    /// presents its sign-in right after `reset()` finds its own screen on top when it skips a
    /// view controller on its way out, as the SDK's own lookup does.
    private func closeReporter() {
        let close = { [weak self] in
            guard let self, let container = self.openReporter else { return }
            self.closeOrEmpty(container, waitsLeft: Self.slideInChecks)
        }
        if Thread.isMainThread {
            close()
        } else {
            DispatchQueue.main.async(execute: close)
        }
    }

    /// How many times, 20 ms apart, `reset()` looks again at a reporter still sliding in: about
    /// two seconds, several times as long as the slide-in takes.
    private static let slideInChecks = 100

    private func closeOrEmpty(_ container: ReporterContainer, waitsLeft: Int, wasOpening: Bool = false) {
        // Still sliding in: wait until it is in, looking again a moment later. (Not by asking the
        // transition coordinator to call back: near the end of a transition it takes the request
        // and never calls.) Such a reporter is then emptied, never closed: the app may already
        // have asked to show a screen of its own over it, which UIKit holds until the slide-in
        // ends, and a close decided now would take that screen along.
        if container.isBeingPresented, waitsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak container] in
                if let container { self?.closeOrEmpty(container, waitsLeft: waitsLeft - 1, wasOpening: true) }
            }
            return
        }
        guard !container.isBeingDismissed, let presenter = container.presentingViewController else { return }
        if !wasOpening, !container.isBeingPresented,
           presenter.presentedViewController === container, container.showsOnlyItsOwnScreensOnTop {
            presenter.dismiss(animated: false)
            // UIKit can decline a dismissal and say nothing: then empty it, as below.
            if presenter.presentedViewController === container, !container.isBeingDismissed {
                container.reporter?.emptyForReset()
                log("reset(): the open reporter didn't close, so it was emptied; nothing in it was sent")
            } else {
                log("reset(): closed the open reporter; nothing in it was sent")
            }
        } else {
            container.reporter?.emptyForReset()
            log("reset(): emptied the open reporter rather than close it over the app's screens; nothing in it was sent")
        }
    }

    private func installShakeDetectorIfNeeded() {
        let alreadyInstalled = withLock { state -> Bool in
            if state.shakeInstalled { return true }
            state.shakeInstalled = true
            return false
        }
        guard !alreadyInstalled else { return }
        ShakeDetector.shared.install()
        ShakeDetector.shared.onShake = { [weak self] in
            self?.presentReporter()
        }
    }

    private func installViewControllerTrackerIfNeeded() {
        let alreadyInstalled = withLock { state -> Bool in
            if state.trackerInstalled { return true }
            state.trackerInstalled = true
            return false
        }
        guard !alreadyInstalled else { return }
        // Set the handler BEFORE installing the swizzle so the first screen's appearance
        // (which can fire synchronously as the window is made key) is never missed.
        ViewControllerTracker.shared.onAppear = { [weak self] viewController in
            self?.viewControllerAppeared(viewController)
        }
        ViewControllerTracker.shared.install()
    }

    private func observeForegroundIfNeeded() {
        let alreadyObserved = withLock { state -> Bool in
            if state.foregroundObserved { return true }
            state.foregroundObserved = true
            return false
        }
        guard !alreadyObserved else { return }
        // Returning to the foreground is a common moment connectivity is restored. Observed on
        // an explicit background queue: `queue: nil` delivers on the POSTING thread, which for
        // `didBecomeActive` is the main thread — and the flush this fires reads the outbox.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: notificationQueue
        ) { [weak self] _ in
            self?.flushPending()
            self?.refreshShakeHintConfig()
            self?.scheduleShakeHint()
        }
        // A hint that was due while a keyboard was up comes once the keyboard is gone.
        NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardDidHideNotification,
            object: nil,
            queue: notificationQueue
        ) { [weak self] _ in
            self?.scheduleShakeHint()
        }
    }

    // MARK: The "Shake to Report" hint

    /// How long after the app becomes active, or the hint's first config arrives, the hint
    /// slides in.
    static let shakeHintDelay: TimeInterval = 1

    /// Ask the server for the hint's config when there is none for this key and endpoint, or it
    /// is a day old (``ShakeHint/refreshIfNeeded(_:serverWait:log:)``). Not when the app has the
    /// hint off: then nothing is asked. Safe from any thread; the file is read on
    /// ``outboxQueue``.
    private func refreshShakeHintConfig() {
        guard let shakeHint else { return }
        let (configuration, wanted) = withLock { ($0.configuration, $0.shakeEnabled && $0.shakeHintEnabled) }
        guard let configuration, wanted else { return }
        outboxQueue.async { [weak self] in
            guard let self else { return }
            shakeHint.refreshIfNeeded(
                configuration,
                serverWait: { self.serverWait(for: $0) != nil },
                log: { self.log($0) }
            )
        }
    }

    /// Look, ``shakeHintDelay`` from now, whether the hint is due. Safe from any thread.
    private func scheduleShakeHint() {
        guard shakeHint != nil, withLock({ $0.shakeEnabled && $0.shakeHintEnabled }) else { return }
        // Which window is in front is noted from the hint's first moment, and not for an app that
        // turned the hint off itself (``WindowOrder``). The dashboard's switch is read later.
        WindowOrder.install()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shakeHintDelay) { [weak self] in
            self?.showShakeHintIfDue()
        }
    }

    /// Show the hint if everything allows it: the SDK is started, shake-to-report and the hint
    /// are on, the config was downloaded for this key and endpoint and has the hint on, the
    /// interval has passed, there is a key window, neither the reporter nor a recording for a
    /// report is in the way, and the hint has somewhere to be seen
    /// (``ShakeHintPresenter/show(_:in:onSeen:)``: the app is in front, with no keyboard, alert
    /// or sheet up, and nothing over its corner). Main
    /// thread. Called more than once for one moment (`start`, "the app is active", a config that
    /// arrives), it shows one hint: the others find it on screen.
    ///
    /// **When it was shown is stored once it was seen**, not as it appears: after a second in
    /// sight. A hint that was cut short before that stays due, and comes at the
    /// next of those moments, at most ``ShakeHint/attemptsPerLaunch`` times in a launch.
    func showShakeHintIfDue() {
        guard let shakeHint else { return }
        let (configuration, wanted, interval, reporterIsUp) = withLock {
            ($0.configuration, $0.shakeEnabled && $0.shakeHintEnabled, $0.shakeHintIntervalDays, $0.presentingReporter)
        }
        guard let configuration, wanted, !reporterIsUp,
              !ShakeHintPresenter.shared.isShowing,
              !ReporterRecordingSession.shared.isInProgress,
              let window = ShakeHintPresenter.hostWindow(),
              let config = shakeHint.config(for: configuration), config.enabled,
              shakeHint.isDue(intervalDays: interval)
        else { return }
        let shown = ShakeHintPresenter.shared.show(
            config, in: window,
            onSeen: { [weak self] in
                shakeHint.markShown()
                self?.log("shake hint: seen — not shown again until its interval has passed")
            }
        )
        guard shown else {
            log(
                "shake hint: due, and not shown now — the app is not in front, a keyboard, an alert or a sheet is "
                    + "up, a view or a window of the app is over its corner, or the window has no room for it. It comes when the keyboard goes or the app is next opened"
            )
            return
        }
        shakeHint.noteAttempt()
        log("shake hint: shown")
    }

    /// The app turned shake-to-report or the hint on or off. Off: a hint on screen goes, at
    /// once. On: its config is asked for if that is due. Safe from any thread.
    private func shakeHintSettingChanged() {
        guard withLock({ $0.shakeEnabled && $0.shakeHintEnabled }) else {
            if Thread.isMainThread {
                ShakeHintPresenter.shared.removeNow()
            } else {
                DispatchQueue.main.async { ShakeHintPresenter.shared.removeNow() }
            }
            return
        }
        refreshShakeHintConfig()
        scheduleShakeHint()
    }

    /// `afterRecording`: the Record flow is bringing the reporter back to its draft. Without the
    /// draft (`reset()` dropped it in between) nothing opens.
    ///
    /// A `reset()` after this call keeps the reporter from opening: whoever asked for it has signed
    /// out. That holds for one in the same turn, and for one on another thread before the main
    /// thread gets to the reporter, so the count of resets is read at the call, not on the main
    /// queue.
    func presentReporter(afterRecording: Bool = false) {
        let resets = withLock { $0.resets }
        DispatchQueue.main.async {
            // The hint is in the window the screenshot is of. It goes now, with no animation,
            // frames before the screenshot is taken (`captureOnceShown`), and so it is in no
            // report and under no reporter.
            ShakeHintPresenter.shared.removeNow()
            guard self.withLock({ $0.resets }) == resets else {
                self.log("presentReporter(): reset() was called after it — the reporter doesn't open.")
                return
            }
            guard self.withLock({ $0.configuration != nil }) else {
                self.log("presentReporter() called before start(apiKey:) — ignored.")
                return
            }

            // The user is recording the screen for a report: the reporter is away on purpose,
            // and its Stop control brings it back with the recording. Opened now (a shake, the
            // app's own button), it would come without the recording, and the clip would then
            // have no draft to join.
            if !afterRecording, ReporterRecordingSession.shared.isInProgress {
                self.log("presentReporter(): the screen is being recorded for a report — ignored; Stop brings the reporter back.")
                return
            }

            // Reject re-entrant presentation (e.g. a rapid double shake, or a shake
            // while the reporter is already up). The latch is cleared when the
            // reporter is dismissed (ReporterViewController.onClose).
            let alreadyPresenting = self.withLock { state -> Bool in
                if state.presentingReporter { return true }
                state.presentingReporter = true
                return false
            }
            guard !alreadyPresenting else { return }

            guard let presenter = UIApplication.cdv_topViewController(),
                  presenter.view.window != nil,
                  !presenter.isBeingDismissed
            else {
                self.withLock { $0.presentingReporter = false }
                self.log("presentReporter(): no view controller available to present from — ignored.")
                return
            }

            // A held draft (returning from the Record flow) reopens instead of capturing a
            // fresh screenshot.
            if let draft = ReporterRecordingSession.shared.takeDraft() {
                self.show(ReporterViewController(restoring: draft), over: presenter)
                return
            }
            if afterRecording {
                self.withLock { $0.presentingReporter = false }
                self.log("presentReporter(): reset() dropped the draft the recording was for — nothing to reopen.")
                return
            }
            // Resolve the screen name, and take the trace, with the screenshot: at submit-time the
            // top VC is the reporter itself, and the app may have shown other screens since.
            guard self.withLock({ $0.screenshotAttachmentEnabled }) else {
                let reporter = ReporterViewController(
                    screenshot: nil, screenName: ScreenName.forReport(over: presenter),
                    traceId: self.currentTraceId, screenshotWanted: false
                )
                self.show(reporter, over: presenter)
                return
            }
            // Capture on the main thread before presenting, so the reporter UI is not part of the
            // screenshot, and once the screen shows what the app changed as it opened the reporter,
            // a frame or two from now, and once the masked views have stopped moving, a second at
            // most: a masked view is then where its block is.
            ScreenshotCapturer.captureOnceShown { screenshot in
                // `reset()` came meanwhile: whoever asked for this reporter has signed out.
                guard self.withLock({ $0.resets }) == resets else {
                    self.withLock { $0.presentingReporter = false }
                    self.log("presentReporter(): reset() was called as the reporter opened — it doesn't open.")
                    return
                }
                guard let presenter = UIApplication.cdv_topViewController(),
                      presenter.view.window != nil,
                      !presenter.isBeingDismissed
                else {
                    self.withLock { $0.presentingReporter = false }
                    self.log("presentReporter(): no view controller available to present from — ignored.")
                    return
                }
                let reporter = ReporterViewController(
                    screenshot: screenshot, screenName: ScreenName.forReport(over: presenter),
                    traceId: self.currentTraceId, screenshotWanted: true
                )
                self.show(reporter, over: presenter)
            }
        }
    }

    /// Present `reporter` over `presenter`. Main thread, with the latch taken.
    private func show(_ reporter: ReporterViewController, over presenter: UIViewController) {
        reporter.onClose = { [weak self] in
            self?.withLock { $0.presentingReporter = false }
        }
        let container = ReporterContainer(rootViewController: reporter)
        container.modalPresentationStyle = .fullScreen
        presenter.present(container, animated: true)
        openReporter = container

        // UIKit can reject a presentation with only a console warning (presenter
        // already presenting, mid-transition). The reporter's deinit backstop
        // clears the latch when that happens; this check surfaces it early. The
        // isBeingPresented guard avoids a false release while UIKit is still
        // setting up a deferred-but-accepted presentation.
        DispatchQueue.main.async { [weak self] in
            if container.presentingViewController == nil, !container.isBeingPresented {
                self?.withLock { $0.presentingReporter = false }
                self?.log("presentReporter(): UIKit did not accept the presentation — latch released.")
            }
        }
    }
    #endif
}
