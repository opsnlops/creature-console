import Common
import Foundation
import NIOConcurrencyHelpers

/// Resolves human-friendly topic components for creatures, preferring names over IDs.
final class CreatureNameResolver: Sendable {

    private struct State {
        var cache: [CreatureIdentifier: String]
        var pendingLookups: Set<CreatureIdentifier>
    }

    private let state: NIOLockedValueBox<State>

    init(initialNames: [CreatureIdentifier: String] = [:]) {
        self.state = NIOLockedValueBox(State(cache: initialNames, pendingLookups: []))
    }

    /// Returns a topic-safe component and optional resolved name for a creature.
    /// If the name is missing and a fetcher is provided, this will fire an async lookup to populate the cache.
    func resolve(
        id: CreatureIdentifier,
        preferredName: String?,
        fetchIfMissing: (@Sendable (CreatureIdentifier) async -> String?)?
    ) -> (topicComponent: String, resolvedName: String?) {

        if let name = preferredName, !name.isEmpty {
            state.withLockedValue { $0.cache[id] = name }
            return (name.topicSlug, name)
        }

        var shouldFetch = false
        if let cached = state.withLockedValue({ $0.cache[id] }) {
            return (cached.topicSlug, cached)
        }

        if fetchIfMissing != nil {
            shouldFetch = state.withLockedValue { value in
                if value.pendingLookups.contains(id) {
                    return false
                }
                value.pendingLookups.insert(id)
                return true
            }
        }

        if shouldFetch, let fetcher = fetchIfMissing {
            Task.detached { [weak self] in
                guard let self else { return }
                let name = await fetcher(id)
                self.state.withLockedValue { value in
                    value.pendingLookups.remove(id)
                    if let name, !name.isEmpty {
                        value.cache[id] = name
                    }
                }
            }
        }

        // Fallback to raw ID if no name available
        return (id, nil)
    }
}
