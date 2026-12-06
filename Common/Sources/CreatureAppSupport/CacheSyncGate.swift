/// Decides when an app may pull its server-backed caches.
///
/// An app imports every cache once at launch, then refreshes them when it comes back to the
/// foreground. Both are triggered by SwiftUI: the launch import from a view's `.task`, and the
/// refresh from a scene-phase change. A scene's phase becomes `.active` a moment *after* its
/// view first appears, so without a gate the "foreground" refresh fires at launch too and
/// fetches every list a second time (issue #319). Two windows, or a quick active→inactive→active
/// flip, can also start refreshes that overlap.
///
/// This gate lets the launch import run exactly once, and lets a refresh run only after the
/// launch import has finished and while no other refresh is running. Keep it inside the actor
/// that does the importing: callers claim a slot with `begin…`, and return it with `finish…`
/// when the work is done.
public struct CacheSyncGate: Sendable, Equatable {

    public enum Phase: Sendable, Equatable {
        /// Nothing has been imported yet.
        case notStarted
        /// The launch import is running.
        case launching
        /// The launch import has finished; refreshes are allowed.
        case ready
    }

    public private(set) var phase: Phase = .notStarted
    public private(set) var isRefreshing = false

    public init() {}

    /// Claims the one launch import. Returns `false` if the launch import has already begun.
    public mutating func beginLaunch() -> Bool {
        guard phase == .notStarted else { return false }
        phase = .launching
        return true
    }

    /// Marks the launch import as finished, so refreshes may run from now on.
    public mutating func finishLaunch() {
        phase = .ready
    }

    /// Claims a refresh. Returns `false` while the launch import hasn't finished (it is already
    /// fetching fresh data) or while another refresh is running.
    public mutating func beginRefresh() -> Bool {
        guard phase == .ready, !isRefreshing else { return false }
        isRefreshing = true
        return true
    }

    /// Returns the refresh slot claimed by `beginRefresh()`.
    public mutating func finishRefresh() {
        isRefreshing = false
    }
}
