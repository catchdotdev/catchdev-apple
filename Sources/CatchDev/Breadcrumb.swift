import Foundation

/// One visited screen in the breadcrumb trail. Foundation-only and value-typed so the
/// trail can be built and unit-tested without UIKit.
struct Breadcrumb: Equatable, Codable {
    /// The longest name kept. All twenty crumbs travel in the report's `meta` field, which the
    /// server drops whole above 16 KB: without a bound, a few titles that hold a whole post would
    /// cost the report the app's own metadata.
    static let maxScreenLength = 200

    /// Human-readable screen name (see `ScreenName.resolve` on iOS).
    let screen: String
    /// ISO 8601 timestamp, same format as ``FeedbackReport/time``.
    let time: String
    /// The trace that began with this visit (``BreadcrumbTrail/traceId``): what the app's
    /// requests carried while the screen showed. Given by the trail as it adds the crumb. `nil`
    /// in a crumb that an SDK older than 0.1.13 left in the outbox.
    var traceId: String?
}

/// A bounded, chronological ring buffer of recently visited screens. When more than
/// `capacity` crumbs are recorded the oldest are dropped, so memory stays constant no
/// matter how long the app runs. `snapshot()` returns an independent copy of the crumbs.
///
/// It also holds the trace of the screen that is showing: one trace per visit. A new trail has
/// one already, which its first crumb takes: the requests that the first screen makes as it
/// appears carry it, before the trail adds the screen. Every crumb after that starts the next.
/// A crumb it leaves out starts none.
///
/// A class, though it holds values, and read only under ``CatchDev``'s lock. A copy of a struct
/// copies its weak references, which holds each object named for a moment and lets it go: when
/// another thread lets go of the same view controller then, that was its last owner, and its
/// `deinit`, the app's own code, ran inside the lock. One that called the SDK waited for itself
/// forever. Read through a class, nothing is copied.
final class BreadcrumbTrail {
    let capacity: Int
    private(set) var crumbs: [Breadcrumb] = []
    /// The trace of the newest visit, which ``CatchDev/traceparent()`` hands out. Never stored
    /// on disk: a report keeps its own.
    private(set) var traceId = TraceContext.newTraceId()
    /// What the newest crumb is about, when the caller said. Held weakly: once that screen or that
    /// name is gone, nothing new is taken for it, though the allocator often gives a new object the
    /// address of one that went. By address alone, a sheet closed and opened again was the same
    /// screen, and its second visit kept the first one's trace.
    private weak var newestScreen: AnyObject?
    private weak var newestGiven: AnyObject?

    /// The newest screen and name, while they are there. Reading a weak reference holds its object,
    /// and the last hold let go runs that object's `deinit`: the app's own code. A caller that
    /// records under a lock takes these first, and lets them go once the lock is let go.
    var newest: [AnyObject] { [newestScreen, newestGiven].compactMap { $0 } }

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    /// Append a crumb, evicting the oldest if the trail is over capacity.
    ///
    /// `screen` is the view controller the crumb is about. The same one isn't added twice in a
    /// row under the same name: an app that names its screen again, or a user who comes back to
    /// it from something that isn't a screen of the app's (a share sheet), has been nowhere else.
    /// Two view controllers with one name are two screens, unless the app gave them that name only
    /// once (`given`): around tabs, or around stacks that an app switches between, a new name is there
    /// a moment before the new page is. A screen or a name that has gone since is never the same.
    ///
    /// A crumb that is added carries the trace of its visit: the trail's own for the first, and a
    /// new one for each after it. Returns whether it was added.
    @discardableResult
    func record(
        _ crumb: Breadcrumb, of screen: AnyObject? = nil, given: AnyObject? = nil
    ) -> Bool {
        guard capacity > 0 else { return false }
        let isTheSame = screen != nil && screen === newestScreen || given != nil && given === newestGiven
        if isTheSame, crumb.screen == crumbs.last?.screen { return false }
        newestScreen = screen
        newestGiven = given
        if !crumbs.isEmpty { traceId = TraceContext.newTraceId() }
        var crumb = crumb
        crumb.traceId = traceId
        crumbs.append(crumb)
        if crumbs.count > capacity {
            crumbs.removeFirst(crumbs.count - capacity)
        }
        return true
    }

    /// The current trail, oldest first. A value copy — safe to hand across threads.
    func snapshot() -> [Breadcrumb] { crumbs }
}

/// Single source of truth for the ISO 8601 timestamps used across the SDK, so report
/// times and breadcrumb times share one formatter and tests stay deterministic. The
/// formatter is cached (constructed once) since `now()` runs on every screen transition;
/// `ISO8601DateFormatter` is safe to reuse for formatting across threads.
enum Timestamp {
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func now() -> String {
        formatter.string(from: Date())
    }

    /// Reads back a timestamp written by ``now()``. Also accepts one without fractional
    /// seconds; `nil` for anything else.
    static func date(from string: String) -> Date? {
        formatter.date(from: string) ?? wholeSecondsFormatter.date(from: string)
    }

    private static let wholeSecondsFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
