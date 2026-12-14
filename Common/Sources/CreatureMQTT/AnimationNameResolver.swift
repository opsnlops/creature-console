import Common
import Foundation
import Metrics
import NIOConcurrencyHelpers

/// Resolves animation IDs to human-friendly names with async fetch and cache refresh support.
/// A name not yet known is `-unknown-` while it is fetched, and handed to `whenResolved` once it
/// is, so the topic can be published again. A lookup that finds nothing is not remembered as a
/// name: it may be asked again after `retryAfter`. Both were how a bird's spoken line stayed
/// "-unknown-" for good (#267).
///
/// Stored and ad-hoc animations are listed by different endpoints and invalidated by different
/// messages, so each part of the cache is refreshed alone. The server invalidates the ad-hoc
/// list on every spoken line, and refreshing the stored names with it re-listed every stored
/// animation each time a bird spoke (#333).
final class AnimationNameResolver: Sendable {

    /// Which list a name belongs to.
    enum Source: Sendable, CaseIterable {
        case stored
        case adHoc

        /// The list's name in logs and metric dimensions.
        var label: String {
            switch self {
            case .stored: "stored"
            case .adHoc: "ad_hoc"
            }
        }
    }

    /// A name found for one animation, and the list that holds it.
    struct Found: Sendable, Equatable {
        let name: String
        let source: Source
    }

    private enum RefreshOutcome: String, CaseIterable {
        /// A fresh list replaced the part.
        case applied
        /// The list could not be had; the names already known were kept.
        case failed
        /// Asked while that list was already loading: folded into one more load.
        case coalesced
    }

    private struct Part {
        /// `nil` until a list has loaded.
        var listed: [AnimationIdentifier: String]?
        /// Names found one at a time that the list did not hold yet. The next load of this list
        /// holds them, or they are gone, so a load clears them. Each part clears only its own.
        var fetched: [AnimationIdentifier: String] = [:]
        var loading = false
        var askedAgain = false
    }

    private struct State {
        var parts: [Source: Part]
        var pendingLookups: Set<AnimationIdentifier> = []
        var failedAt: [AnimationIdentifier: Date] = [:]

        func name(for id: AnimationIdentifier) -> String? {
            for source in Source.allCases {
                if let name = parts[source]?.listed?[id] ?? parts[source]?.fetched[id] {
                    return name
                }
            }
            return nil
        }
    }

    private let state: NIOLockedValueBox<State>
    private let unknownName = "-unknown-"
    private let retryAfter: TimeInterval
    private let refreshCounters: [Source: [RefreshOutcome: Counter]]

    /// A part given no names starts unloaded, and is loaded with the next invalidation.
    init(
        stored: [AnimationIdentifier: String]? = nil,
        adHoc: [AnimationIdentifier: String]? = nil,
        retryAfter: TimeInterval = 300
    ) {
        self.state = NIOLockedValueBox(
            State(parts: [.stored: Part(listed: stored), .adHoc: Part(listed: adHoc)]))
        self.retryAfter = retryAfter
        self.refreshCounters = Dictionary(
            uniqueKeysWithValues: Source.allCases.map { source in
                (
                    source,
                    Dictionary(
                        uniqueKeysWithValues: RefreshOutcome.allCases.map { outcome in
                            (
                                outcome,
                                Counter(
                                    label: "creature_mqtt.animation_names.refreshes",
                                    dimensions: [
                                        ("source", source.label), ("outcome", outcome.rawValue),
                                    ])
                            )
                        })
                )
            })
    }

    /// Returns a cached name for the given ID, or `-unknown-` while one is fetched. A fetched
    /// name is cached with the list it was found in and handed to `whenResolved`; a failed fetch
    /// is not cached.
    func resolve(
        id: AnimationIdentifier?,
        fetchIfMissing: (@Sendable (AnimationIdentifier) async -> Found?)?,
        whenResolved: (@Sendable (String) -> Void)? = nil
    ) -> String {

        guard let id else { return unknownName }

        if let cached = state.withLockedValue({ $0.name(for: id) }) {
            return cached
        }

        guard let fetchIfMissing else { return unknownName }
        let now = Date()
        let retryAfter = retryAfter
        let shouldFetch = state.withLockedValue { value -> Bool in
            if value.pendingLookups.contains(id) { return false }
            if let failed = value.failedAt[id], now.timeIntervalSince(failed) < retryAfter {
                return false
            }
            value.pendingLookups.insert(id)
            return true
        }
        if shouldFetch {
            Task.detached { [weak self] in
                let found = await fetchIfMissing(id)
                guard let self else { return }
                self.state.withLockedValue { value in
                    value.pendingLookups.remove(id)
                    if let found {
                        value.parts[found.source, default: Part()].fetched[id] = found.name
                        value.failedAt[id] = nil
                    } else {
                        value.failedAt[id] = Date()
                    }
                }
                if let found { whenResolved?(found.name) }
            }
        }

        return unknownName
    }

    /// The lists to load after `invalidated` changed: that one, and any list that has never
    /// loaded. A list that could not be had at start-up is asked for again with the next
    /// invalidation of either kind, not only when its own changes, which may be never.
    func sources(toRefreshAfter invalidated: Source) -> [Source] {
        let unloaded = state.withLockedValue { value in
            Source.allCases.filter { value.parts[$0]?.listed == nil }
        }
        return [invalidated] + unloaded.filter { $0 != invalidated }
    }

    /// Loads one part of the cache afresh from `list`. The other part is kept.
    ///
    /// - One load of a list runs at a time. Asked again while one runs - the ad-hoc list is
    ///   invalidated with every spoken line - it loads once more when that one ends, however many
    ///   times it was asked. The last load always starts after the last change.
    /// - A list that could not be had (`nil`) keeps the names already known: a failed request is
    ///   not news that every animation is gone.
    func refresh(
        _ source: Source, from list: @Sendable () async -> [AnimationIdentifier: String]?
    ) async {
        let starts = state.withLockedValue { value -> Bool in
            if value.parts[source, default: Part()].loading {
                value.parts[source, default: Part()].askedAgain = true
                return false
            }
            value.parts[source, default: Part()].loading = true
            return true
        }
        guard starts else {
            count(source, .coalesced)
            return
        }
        var again = true
        while again {
            let names = await list()
            count(source, names == nil ? .failed : .applied)
            let now = Date()
            let retryAfter = retryAfter
            again = state.withLockedValue { value -> Bool in
                if let names {
                    value.parts[source, default: Part()].listed = names
                    value.parts[source, default: Part()].fetched.removeAll()
                    // A name the list now holds is no longer failing, and an old failure has
                    // served its wait. Lookups still failing keep their backoff.
                    value.failedAt = value.failedAt.filter { id, failed in
                        names[id] == nil && now.timeIntervalSince(failed) < retryAfter
                    }
                }
                let askedAgain = value.parts[source, default: Part()].askedAgain
                value.parts[source, default: Part()].askedAgain = false
                value.parts[source, default: Part()].loading = askedAgain
                return askedAgain
            }
        }
    }

    private func count(_ source: Source, _ outcome: RefreshOutcome) {
        refreshCounters[source]?[outcome]?.increment()
    }
}
