import Common
import Foundation
import NIOConcurrencyHelpers
import Testing

@testable import creature_mqtt

/// Animation names are refreshed one list at a time (#333). The server invalidates the ad-hoc
/// list on every spoken line, and asking for the stored list with it cost the server a span per
/// stored animation, each time a bird spoke.
@Suite("Refreshing animation names one list at a time", .timeLimit(.minutes(1)))
struct AnimationNameRefreshTests {

    private func name(_ id: AnimationIdentifier, in resolver: AnimationNameResolver) -> String {
        resolver.resolve(id: id, fetchIfMissing: nil)
    }

    private func makeProcessor(
        _ resolver: AnimationNameResolver,
        listing: @escaping @Sendable (AnimationNameResolver.Source) -> Void
    ) -> MQTTMessageProcessor {
        MQTTMessageProcessor(
            mqttClient: StubMQTTPublisher(), logLevel: .critical,
            nameResolver: CreatureNameResolver(), fetchCreatureName: { _ in nil },
            animationNameResolver: resolver, fetchAnimationName: { _, _ in nil },
            listAnimationNames: { source in
                listing(source)
                return [:]
            }, retainMessages: false)
    }

    @Test("Each invalidation asks again for the list it names, and only that one")
    func invalidationListsOnlyWhatChanged() async {
        let listed = AsyncStream<AnimationNameResolver.Source>.makeStream()
        let processor = makeProcessor(AnimationNameResolver(stored: [:], adHoc: [:])) {
            listed.continuation.yield($0)
        }
        var lists = listed.stream.makeAsyncIterator()

        await processor.processCacheInvalidation(CacheInvalidation(cacheType: .adHocAnimationList))
        #expect(await lists.next() == .adHoc)

        // The lists are asked for in order, so one asked for by the sound invalidations would
        // come before the stored list.
        await processor.processCacheInvalidation(CacheInvalidation(cacheType: .soundList))
        await processor.processCacheInvalidation(CacheInvalidation(cacheType: .adHocSoundList))
        await processor.processCacheInvalidation(CacheInvalidation(cacheType: .animation))
        #expect(await lists.next() == .stored)
    }

    @Test("A list that never loaded is asked for again with the next invalidation of either kind")
    func unloadedListIsRetried() async {
        let resolver = AnimationNameResolver(adHoc: [:])
        #expect(resolver.sources(toRefreshAfter: .adHoc) == [.adHoc, .stored])

        await resolver.refresh(.stored) { nil }
        #expect(resolver.sources(toRefreshAfter: .adHoc) == [.adHoc, .stored])

        await resolver.refresh(.stored) { ["wave": "Wave"] }
        #expect(resolver.sources(toRefreshAfter: .adHoc) == [.adHoc])
        #expect(resolver.sources(toRefreshAfter: .stored) == [.stored])
    }

    @Test("Refreshing the ad-hoc names keeps the stored ones")
    func adHocRefreshKeepsStoredNames() async {
        let resolver = AnimationNameResolver(
            stored: ["wave": "Wave"], adHoc: ["line-1": "Mango - 20:00 - hello"])

        await resolver.refresh(.adHoc) { ["line-2": "Beaky - 20:01 - touchdown"] }

        #expect(name("wave", in: resolver) == "Wave")
        #expect(name("line-2", in: resolver) == "Beaky - 20:01 - touchdown")
        #expect(name("line-1", in: resolver) == "-unknown-")
    }

    @Test("A list that could not be had keeps the names already known")
    func failedListKeepsNames() async {
        let resolver = AnimationNameResolver(stored: ["wave": "Wave"])

        await resolver.refresh(.stored) { nil }

        #expect(name("wave", in: resolver) == "Wave")
    }

    /// Resolves `id` by fetching `found`, and returns once the fetched name is cached.
    private func fetch(
        _ id: AnimationIdentifier, as found: AnimationNameResolver.Found,
        into resolver: AnimationNameResolver
    ) async {
        let resolved = AsyncStream<Void>.makeStream()
        _ = resolver.resolve(
            id: id, fetchIfMissing: { _ in found },
            whenResolved: { _ in resolved.continuation.yield() })
        for await _ in resolved.stream { break }
    }

    @Test("A refresh drops the names fetched from its own list, and keeps the other list's")
    func refreshDropsOnlyItsOwnFetchedNames() async {
        let resolver = AnimationNameResolver(stored: [:], adHoc: [:])
        await fetch("wave-2", as: .init(name: "Wave 2", source: .stored), into: resolver)
        await fetch(
            "line-3", as: .init(name: "Kenny - 20:02 - fetched", source: .adHoc), into: resolver)

        await resolver.refresh(.adHoc) { ["line-4": "Kenny - 20:03 - listed"] }

        // A stored animation found one at a time does not flicker to "-unknown-" with every
        // spoken line.
        #expect(name("wave-2", in: resolver) == "Wave 2")
        #expect(name("line-3", in: resolver) == "-unknown-")
        #expect(name("line-4", in: resolver) == "Kenny - 20:03 - listed")
    }

    @Test("Asked again while a list loads, it loads once more, however many times it was asked")
    func overlappingRefreshesAreFoldedIntoOne() async {
        let resolver = AnimationNameResolver(adHoc: [:])
        let started = AsyncStream<Int>.makeStream()
        let gates = (0..<2).map { _ in AsyncStream<Void>.makeStream() }
        let calls = NIOLockedValueBox(0)
        let list: @Sendable () async -> [AnimationIdentifier: String]? = {
            let call = calls.withLockedValue { value -> Int in
                value += 1
                return value - 1
            }
            started.continuation.yield(call)
            for await _ in gates[call].stream { break }
            return ["line-\(call)": "load \(call)"]
        }
        var starts = started.stream.makeAsyncIterator()

        let first = Task { await resolver.refresh(.adHoc, from: list) }
        #expect(await starts.next() == 0)
        // Three more spoken lines while the first load runs: each returns at once.
        for _ in 0..<3 { await resolver.refresh(.adHoc, from: list) }

        gates[0].continuation.yield()
        #expect(await starts.next() == 1)
        gates[1].continuation.yield()
        await first.value

        #expect(calls.withLockedValue { $0 } == 2)
        #expect(name("line-1", in: resolver) == "load 1")
        #expect(name("line-0", in: resolver) == "-unknown-")
    }
}
