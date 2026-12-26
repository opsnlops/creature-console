import Foundation
import InMemoryTracing
import Instrumentation
import Observability
import TestTracing
import Testing
import Tracing
import WorldCore

@testable import creature_world

@Suite("Authoritative World actor")
struct WorldTests {
    @Test("Concurrent submissions remain ordered while persistence is suspended")
    func concurrentSubmissionsAreOrdered() async throws {
        let store = TestWorldStore(blockFirstAppend: true)
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let stream = try await world.subscribe()
        var iterator = stream.makeAsyncIterator()
        let firstEvent = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000001",
            sourceEventID: "source-1"
        )
        let secondEvent = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000002",
            sourceEventID: "source-2"
        )

        let firstTask = Task { try await world.accept(firstEvent) }
        while await store.appendAttemptCount == 0 {
            await Task.yield()
        }

        let secondTask = Task { try await world.accept(secondEvent) }
        while await world.pendingEventCount < 2 {
            await Task.yield()
        }

        // The actor remains responsive while the first persistence operation is suspended.
        #expect(await world.pendingEventCount == 2)
        await store.releaseFirstAppend()

        let firstAcceptance = try await firstTask.value
        let secondAcceptance = try await secondTask.value
        let firstDelta = try #require(await iterator.next())
        let secondDelta = try #require(await iterator.next())

        #expect(firstAcceptance.disposition == .accepted)
        #expect(secondAcceptance.disposition == .accepted)
        #expect(firstAcceptance.event.worldSequence == 1)
        #expect(secondAcceptance.event.worldSequence == 2)
        #expect(firstDelta.event.eventID == firstEvent.eventID)
        #expect(secondDelta.event.eventID == secondEvent.eventID)
        #expect(await store.appendedEventIDs == [firstEvent.eventID, secondEvent.eventID])
        #expect(await world.pendingEventCount == 0)
    }

    @Test("Reducers emit ordered facts, derived events, and subscription deltas")
    func reducersAndDerivedEventsAreDeterministic() async throws {
        let store = TestWorldStore()
        let rootType = try WorldEventType(validating: "test.root")
        let derivedType = try WorldEventType(validating: "test.derived")
        let derivedEventID = try EventID(validating: "00000000-0000-0000-0000-000000000011")
        let factID = try FactID(validating: "fact:00000000-0000-0000-0000-000000000012")
        let derivedEvent = try makeEvent(
            eventID: derivedEventID.rawValue,
            type: derivedType,
            sourceEventID: "derived-1"
        )
        let rootReducer = TestWorldReducer(eventTypes: [rootType]) { _ in
            WorldReduction(derivedEvents: [derivedEvent])
        }
        let derivedReducer = TestWorldReducer(eventTypes: [derivedType]) { event in
            let fact = try Fact(
                factID: factID,
                subjectID: try EntityID(validating: "place:workshop"),
                predicate: "test.last-event",
                value: .string(event.eventID.rawValue),
                epistemic: EpistemicState(type: .inferred, confidence: 1),
                validFrom: Self.receivedAt,
                derivedFrom: [.event(event.eventID)],
                producer: FactProducer(kind: "reducer", id: "test", version: "1")
            )
            return WorldReduction(changedFacts: [fact])
        }
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [rootReducer, derivedReducer],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let stream = try await world.subscribe()
        var iterator = stream.makeAsyncIterator()
        let rootEvent = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000010",
            type: rootType,
            sourceEventID: "root-1"
        )

        let acceptance = try await world.accept(rootEvent)
        let rootDelta = try #require(await iterator.next())
        let derivedDelta = try #require(await iterator.next())

        #expect(acceptance.disposition == .accepted)
        #expect(rootDelta.event.eventID == rootEvent.eventID)
        #expect(rootDelta.event.worldSequence == 1)
        #expect(rootDelta.changedFacts.isEmpty)
        #expect(derivedDelta.event.eventID == derivedEventID)
        #expect(derivedDelta.event.worldSequence == 2)
        #expect(derivedDelta.event.causedBy == [.event(rootEvent.eventID)])
        #expect(derivedDelta.changedFacts.map(\.factID) == [factID])
        #expect(await store.savedFactIDs == [factID])
        #expect(await world.publishedDeltaCount == 2)

        let duplicate = try await world.accept(rootEvent)
        #expect(duplicate.disposition == .duplicateEvent)
        #expect(duplicate.event.worldSequence == 1)
        #expect(await store.savedFactIDs == [factID])
        #expect(await world.publishedDeltaCount == 2)
    }

    @Test("The real world knows: an observed arrival retracts what was reported about where")
    func observedPresenceRetractsReportedPresence() async throws {
        let store = TestWorldStore()
        let april = try EntityID(validating: "person:april")
        func reported(_ predicate: String, _ value: String, type: EpistemicType = .reported)
            throws -> Fact
        {
            try Fact(
                subjectID: april, predicate: predicate, value: .string(value),
                epistemic: EpistemicState(type: type, confidence: 1),
                validFrom: Date(timeIntervalSince1970: 1_788_990_000),
                validTo: Date(timeIntervalSince1970: 1_789_100_000),
                derivedFrom: [], producer: FactProducer(kind: "reducer", id: "given", version: "1"))
        }
        // What Kenny learned at ten, what a wizard said, and what the world assumes.
        let location = try reported("presence.location", "at the doctor")
        let expected = try reported("presence.expected", "back by three")
        let audible = try reported("presence.physically_audible", "true", type: .assumed)
        let unrelated = try reported("person.relationship", "the one who feeds us")
        for fact in [location, expected, audible, unrelated] { try await store.save(fact) }

        let world = World(
            eventStore: store, factStore: store, reducers: [HouseReducer()],
            clock: FixedWorldClock(now: Self.receivedAt))
        var iterator = try await world.subscribe().makeAsyncIterator()
        await store.watchScopes()
        let arrived = try WorldEventEnvelope(
            eventID: EventID(validating: "00000000-0000-0000-0000-000000000030"),
            type: HouseEvents.personArrived,
            occurredAt: Date(timeIntervalSince1970: 1_788_999_000),
            source: EventSource(id: SourceID(validating: "home-assistant:tracker"), kind: "house"),
            subjectIDs: [april], epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: [:])
        _ = try await world.accept(arrived)
        // The retraction's lookup and every write ran inside the event's span sample (#347).
        #expect(await store.unscopedCalls.isEmpty)

        let delta = try #require(await iterator.next())
        let changed = Dictionary(
            uniqueKeysWithValues: delta.changedFacts.map { ($0.predicate, $0) })
        #expect(changed[WorldFacts.personState]?.value == .string("home"))
        // The reported presence facts are ended by null facts that point at the arrival and at
        // what they ended - Why? can show "because April came home".
        for predicate in ["presence.location", "presence.expected"] {
            let gone = try #require(changed[predicate])
            #expect(gone.value == .null)
            #expect(gone.derivedFrom.contains(.event(arrived.eventID)))
            #expect(gone.validTo == arrived.occurredAt.addingTimeInterval(1))
        }
        #expect(changed["presence.physically_audible"] == nil)
        #expect(changed["person.relationship"] == nil)
        let current = await store.currentFacts(
            subjectID: april, at: arrived.occurredAt.addingTimeInterval(5))
        #expect(
            Set(current.map(\.predicate))
                == [WorldFacts.personState, "presence.physically_audible", "person.relationship"])
        let ended = try #require(await store.fact(location.factID))
        #expect(ended.supersededBy == changed["presence.location"]?.factID)
    }

    @Test("News told late ends nothing learned since it happened (#300)")
    func lateNewsEndsNothingNewer() async throws {
        let store = TestWorldStore()
        let april = try EntityID(validating: "person:april")
        let left = Date(timeIntervalSince1970: 1_788_999_000)
        func place(_ predicate: String, _ date: Date) throws -> Fact {
            try Fact(
                subjectID: april, predicate: predicate, value: .string("out"),
                epistemic: EpistemicState(type: .reported, confidence: 1), validFrom: date,
                derivedFrom: [], producer: FactProducer(kind: "reducer", id: "given", version: "1"))
        }
        // Told before she left, the moment she left, and since.
        let before = try place("presence.expected", left.addingTimeInterval(-60))
        let same = try place("presence.location", left)
        let since = try place("presence.place", left.addingTimeInterval(900))
        for fact in [before, same, since] { try await store.save(fact) }
        let world = World(
            eventStore: store, factStore: store, reducers: [HouseReducer()],
            clock: FixedWorldClock(now: Self.receivedAt))
        _ = try await world.accept(
            try WorldEventEnvelope(
                eventID: EventID(validating: "00000000-0000-0000-0000-000000000300"),
                type: HouseEvents.personLeft, occurredAt: left,
                source: EventSource(
                    id: SourceID(validating: "home-assistant:tracker"), kind: "house"),
                subjectIDs: [april], epistemic: EpistemicState(type: .observed, confidence: 1),
                payload: [:]))
        #expect(await store.fact(before.factID)?.supersededBy != nil)
        #expect(await store.fact(same.factID)?.supersededBy != nil)
        #expect(await store.fact(since.factID) == since)
    }

    @Test("A visit that ends, ends: what it was for goes with who was expected (#228)")
    func endingAVisitorEndsTheVisit() async throws {
        // 2026-10-14: the birds kept the propane supplier as expected and as "to refill the
        // big tank", until midnight; April said at 1:50 PM they were long gone.
        let supplier = try EntityID(validating: "thing:propane-supplier")
        let morning = Date(timeIntervalSince1970: 1_791_990_000)
        let midnight = morning.addingTimeInterval(56_000)
        func kept(_ predicate: String, _ value: String) throws -> Fact {
            try Fact(
                subjectID: supplier, predicate: predicate, value: .string(value),
                epistemic: EpistemicState(type: .reported, confidence: 1),
                validFrom: morning, validTo: midnight, derivedFrom: [],
                producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
        }
        let expected = try kept(WorldFacts.visitorExpected, "today, refilling the big tank")
        let purpose = try kept("visitor.purpose", "refill the big tank")
        let description = try kept(WorldFacts.personDescription, "our propane supplier")

        func cast(_ predicate: String, _ value: WorldJSONValue, id: Int) throws
            -> WorldEventEnvelope
        {
            try WorldEventEnvelope(
                eventID: EventID(
                    validating: "00000000-0000-0000-0000-0000000000\(40 + id)"),
                type: GivenFactAnnouncement.eventType,
                occurredAt: morning.addingTimeInterval(19_800),
                source: EventSource(
                    id: SourceID(validating: "mind:beaky"), kind: "mind",
                    sourceEventID: "learned:\(id)"),
                subjectIDs: [supplier], epistemic: EpistemicState(type: .reported, confidence: 1),
                payload: [
                    "subject_id": .string(supplier.rawValue),
                    "predicate": .string(predicate), "value": value,
                    "valid_for_seconds": .number(1),
                ])
        }

        // Ended with `none`, or said to be away: either way the visit is over.
        for ending in [
            try cast(WorldFacts.visitorExpected, .null, id: 0),
            try cast(WorldFacts.personState, .string("away"), id: 1),
        ] {
            let store = TestWorldStore()
            for fact in [expected, purpose, description] { try await store.save(fact) }
            let world = World(
                eventStore: store, factStore: store, reducers: [GivenFactReducer()],
                clock: FixedWorldClock(now: Self.receivedAt))
            _ = try await world.accept(ending)

            let current = await store.currentFacts(
                subjectID: supplier, at: ending.occurredAt.addingTimeInterval(5))
            #expect(!current.contains { $0.predicate.hasPrefix("visitor.") && $0.value != .null })
            // Who they are is not the visit.
            #expect(current.contains { $0.predicate == WorldFacts.personDescription })
        }

        // A visitor who is still expected keeps what the visit is for.
        let store = TestWorldStore()
        for fact in [expected, purpose] { try await store.save(fact) }
        let world = World(
            eventStore: store, factStore: store, reducers: [GivenFactReducer()],
            clock: FixedWorldClock(now: Self.receivedAt))
        let later = try cast(WorldFacts.visitorExpected, .string("back at four"), id: 2)
        _ = try await world.accept(later)
        let current = await store.currentFacts(
            subjectID: supplier, at: later.occurredAt.addingTimeInterval(5))
        #expect(current.contains { $0.predicate == "visitor.purpose" })
    }

    @Test("Duplicate source events are not reduced or published")
    func duplicateSourceEventsAreIdempotent() async throws {
        let store = TestWorldStore()
        let eventType = try WorldEventType(validating: "test.observed")
        let factID = try FactID(validating: "fact:00000000-0000-0000-0000-000000000022")
        let reducer = TestWorldReducer(eventTypes: [eventType]) { event in
            WorldReduction(changedFacts: [try makeFact(factID: factID, event: event)])
        }
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [reducer],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let first = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000020",
            type: eventType,
            sourceEventID: "same-source-event"
        )
        let duplicateSource = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000021",
            type: eventType,
            sourceEventID: "same-source-event"
        )

        await store.watchScopes()
        let accepted = try await world.accept(first)
        let duplicate = try await world.accept(duplicateSource)
        // Including the duplicate's processing-marker check (#347).
        #expect(await store.unscopedCalls.isEmpty)

        #expect(accepted.disposition == .accepted)
        #expect(duplicate.disposition == .duplicateSourceEvent)
        #expect(duplicate.event.eventID == first.eventID)
        #expect(await store.savedFactIDs == [factID])
        #expect(await world.publishedDeltaCount == 1)
    }

    @Test(
        "A duplicate older than its marker's lifetime was processed; a newer one is recovered (#259)"
    )
    func expiredMarkerIsNotUnprocessed() async throws {
        let store = TestWorldStore()
        let eventType = try WorldEventType(validating: "test.announced")
        let reducer = TestWorldReducer(eventTypes: [eventType]) { event in
            WorldReduction(changedFacts: [try makeFact(factID: .generated(), event: event)])
        }
        func world(after days: Double) -> World {
            World(
                eventStore: store, factStore: store, reducers: [reducer],
                clock: FixedWorldClock(now: Self.receivedAt.addingTimeInterval(days * 86_400)))
        }
        let event = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000023", type: eventType,
            sourceEventID: "announced-at-start")
        _ = try await world(after: 0).accept(event)
        #expect(await store.savedFactIDs.count == 1)

        // A day later its marker is gone: appended and never reduced, so it is reduced now.
        await store.forgetProcessed(event.eventID)
        _ = try await world(after: 1).accept(event)
        #expect(await store.savedFactIDs.count == 2)

        // Eight days later its marker is gone again: the TTL took it, not a crash.
        await store.forgetProcessed(event.eventID)
        let late = try await world(after: 8).accept(event)
        #expect(late.disposition == .duplicateEvent)
        #expect(await store.savedFactIDs.count == 2)
    }

    @Test("Matching reducers run in registration order")
    func reducersRunInRegistrationOrder() async throws {
        let store = TestWorldStore()
        let eventType = try WorldEventType(validating: "test.ordered")
        let firstFactID = try FactID(
            validating: "fact:00000000-0000-0000-0000-000000000031"
        )
        let secondFactID = try FactID(
            validating: "fact:00000000-0000-0000-0000-000000000032"
        )
        let unrelatedType = try WorldEventType(validating: "test.unrelated")
        let reducers = [
            TestWorldReducer(eventTypes: [eventType]) { event in
                WorldReduction(
                    changedFacts: [try makeFact(factID: firstFactID, event: event)]
                )
            },
            TestWorldReducer(eventTypes: [unrelatedType]) { _ in
                Issue.record("An unrelated reducer was dispatched")
                return WorldReduction()
            },
            TestWorldReducer(eventTypes: [eventType]) { event in
                WorldReduction(
                    changedFacts: [try makeFact(factID: secondFactID, event: event)]
                )
            },
        ]
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: reducers,
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let stream = try await world.subscribe()
        var iterator = stream.makeAsyncIterator()
        let event = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000030",
            type: eventType,
            sourceEventID: "ordered-1"
        )

        _ = try await world.accept(event)
        let delta = try #require(await iterator.next())

        #expect(delta.changedFacts.map(\.factID) == [firstFactID, secondFactID])
        #expect(await store.savedFactIDs == [firstFactID, secondFactID])
    }

    @Test("An accepted event is safely retried after reducer output persistence fails")
    func acceptedEventCanBeRetried() async throws {
        let store = TestWorldStore(failFirstFactSave: true)
        let eventType = try WorldEventType(validating: "test.retry")
        let factID = try FactID(validating: "fact:00000000-0000-0000-0000-000000000041")
        let reducer = TestWorldReducer(eventTypes: [eventType]) { event in
            WorldReduction(changedFacts: [try makeFact(factID: factID, event: event)])
        }
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [reducer],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let event = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000040",
            type: eventType,
            sourceEventID: "retry-1"
        )

        await #expect(throws: TestWorldStoreError.factSaveFailed) {
            try await world.accept(event)
        }
        let retried = try await world.accept(event)

        #expect(retried.disposition == .duplicateEvent)
        #expect(await store.savedFactIDs == [factID])
        #expect(await store.processedEventIDsSnapshot == [event.eventID])
        #expect(await world.publishedDeltaCount == 1)
    }

    @Test("A causal batch cannot emit an unbounded number of derived events")
    func derivedEventsAreBounded() async throws {
        let store = TestWorldStore()
        let eventType = try WorldEventType(validating: "test.fanout")
        let firstDerived = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000051",
            type: eventType,
            sourceEventID: "fanout-child-1"
        )
        let secondDerived = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000052",
            type: eventType,
            sourceEventID: "fanout-child-2"
        )
        let reducer = TestWorldReducer(eventTypes: [eventType]) { event in
            guard event.causedBy.isEmpty else { return WorldReduction() }
            return WorldReduction(derivedEvents: [firstDerived, secondDerived])
        }
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [reducer],
            clock: FixedWorldClock(now: Self.receivedAt),
            limits: WorldLimits(maximumDerivedEventsPerAcceptance: 1)
        )
        let event = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000050",
            type: eventType,
            sourceEventID: "fanout-root"
        )

        await #expect(throws: WorldProcessingError.derivedEventLimitExceeded(limit: 1)) {
            try await world.accept(event)
        }
        #expect(await store.processedEventIDsSnapshot.isEmpty)
        #expect(await world.publishedDeltaCount == 0)
    }

    @Test("A restart after a partial completion marker preserves idempotent durable state")
    func restartAfterPartialMarkerFailureIsIdempotent() async throws {
        let store = TestWorldStore(failMarkAttempt: 2)
        let rootType = try WorldEventType(validating: "test.marker-root")
        let derivedType = try WorldEventType(validating: "test.marker-derived")
        let rootFactID = try FactID(
            validating: "fact:00000000-0000-0000-0000-000000000153"
        )
        let derivedFactID = try FactID(
            validating: "fact:00000000-0000-0000-0000-000000000154"
        )
        let derived = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000054",
            type: derivedType,
            sourceEventID: "marker-child"
        )
        let rootReducer = TestWorldReducer(eventTypes: [rootType]) { event in
            WorldReduction(
                changedFacts: [try makeFact(factID: rootFactID, event: event)],
                derivedEvents: [derived]
            )
        }
        let derivedReducer = TestWorldReducer(eventTypes: [derivedType]) { event in
            WorldReduction(
                changedFacts: [try makeFact(factID: derivedFactID, event: event)]
            )
        }
        let firstWorld = World(
            eventStore: store,
            factStore: store,
            reducers: [rootReducer, derivedReducer],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let root = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000053",
            type: rootType,
            sourceEventID: "marker-root"
        )

        await #expect(throws: TestWorldStoreError.markProcessedFailed) {
            try await firstWorld.accept(root)
        }
        #expect(await firstWorld.publishedDeltaCount == 2)
        #expect(await store.processedEventIDsSnapshot == [derived.eventID])

        // Reconstructing World simulates a process restart. Only the durable store survives.
        let restartedWorld = World(
            eventStore: store,
            factStore: store,
            reducers: [rootReducer, derivedReducer],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let retried = try await restartedWorld.accept(root)

        #expect(retried.disposition == .duplicateEvent)
        #expect(await restartedWorld.publishedDeltaCount == 1)
        #expect(
            await store.appendedEventIDs == [
                root.eventID, derived.eventID, root.eventID, derived.eventID,
            ]
        )
        #expect(await store.savedFactIDs == [rootFactID, derivedFactID])
        #expect(
            await store.factSaveAttemptIDs == [rootFactID, derivedFactID, rootFactID]
        )
        #expect(await store.processedEventIDsSnapshot == Set([root.eventID, derived.eventID]))
    }

    @Test("The acceptance queue rejects excess work while persistence is stalled")
    func acceptanceQueueIsBounded() async throws {
        let store = TestWorldStore(blockFirstAppend: true)
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt),
            limits: WorldLimits(maximumPendingAcceptances: 1)
        )
        let first = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000055",
            sourceEventID: "queue-1"
        )
        let second = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000056",
            sourceEventID: "queue-2"
        )
        let firstTask = Task { try await world.accept(first) }
        while await store.appendAttemptCount == 0 {
            await Task.yield()
        }

        await #expect(throws: WorldProcessingError.queueFull(limit: 1)) {
            try await world.accept(second)
        }
        await store.releaseFirstAppend()
        _ = try await firstTask.value

        #expect(await store.appendedEventIDs == [first.eventID])
        #expect(await world.pendingEventCount == 0)
    }

    @Test("A slow subscriber is disconnected instead of consuming unbounded memory")
    func slowSubscriberIsDisconnected() async throws {
        let store = TestWorldStore()
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt),
            limits: WorldLimits(subscriptionBufferCapacity: 1)
        )
        let stream = try await world.subscribe()
        var iterator = stream.makeAsyncIterator()
        let first = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000060",
            sourceEventID: "subscriber-1"
        )
        let second = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000061",
            sourceEventID: "subscriber-2"
        )

        _ = try await world.accept(first)
        _ = try await world.accept(second)

        #expect(try await iterator.next()?.event.eventID == first.eventID)
        await #expect(
            throws: WorldSubscriptionError.fellBehind(bufferCapacity: 1)
        ) {
            try await iterator.next()
        }
    }

    @Test("The actor bounds the number of live subscriptions")
    func subscriptionCountIsBounded() async throws {
        let store = TestWorldStore()
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt),
            limits: WorldLimits(maximumSubscriptions: 1)
        )

        let firstSubscription = try await world.subscribe()
        _ = firstSubscription
        await #expect(
            throws: WorldSubscriptionError.subscriptionLimitReached(limit: 1)
        ) {
            try await world.subscribe()
        }
    }

    @Test("Finishing subscriptions releases waiting consumers")
    func finishingSubscriptionsReleasesConsumers() async throws {
        let store = TestWorldStore()
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        let stream = try await world.subscribe()

        await world.finishSubscriptions()

        var iterator = stream.makeAsyncIterator()
        #expect(try await iterator.next() == nil)
    }

    @Test("Processing spans preserve parent context and exclude event payloads")
    func processingTelemetryIsPrivacySafeAndConnected() async throws {
        let tracer = testTracer
        let store = TestWorldStore()
        let world = World(
            eventStore: store,
            factStore: store,
            reducers: [],
            clock: FixedWorldClock(now: Self.receivedAt)
        )
        var event = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000070",
            sourceEventID: "telemetry-1"
        )
        let privateValue = "private payload must not reach telemetry"
        event.payload["private"] = .string(privateValue)

        try await withSpan("test.ingress") { _ in
            _ = try await world.accept(event)
        }

        let spans = tracer.finishedSpans
        let ingressSpan = try #require(spans.first { $0.operationName == "test.ingress" })
        let acceptanceSpan = try #require(
            spans.first {
                $0.operationName == "world.event.accept"
                    && $0.attributes.get("world.event.id")
                        == .string("00000000-0000-0000-0000-000000000070")
            }
        )
        let processingSpan = try #require(
            spans.first {
                $0.operationName == "world.event.process"
                    && $0.attributes.get("world.event.id")
                        == .string("00000000-0000-0000-0000-000000000070")
            }
        )

        #expect(acceptanceSpan.parentSpanID == ingressSpan.spanID)
        #expect(processingSpan.parentSpanID == acceptanceSpan.spanID)
        #expect(processingSpan.traceID == ingressSpan.traceID)
        #expect(
            processingSpan.attributes.get("world.event.id")
                == .string("00000000-0000-0000-0000-000000000070"))
        #expect(processingSpan.attributes.get("world.event.type") == .string("test.observed"))
        #expect(!String(describing: acceptanceSpan.attributes).contains(privateValue))
        #expect(!String(describing: processingSpan.attributes).contains(privateValue))
        // No trace carried, nothing to link.
        #expect(acceptanceSpan.links.isEmpty)

        // A fact the Bridge made in a poll, delivered in another request: the acceptance is
        // linked to the poll's trace, and stays a child of the delivery (#213).
        var carried = try makeEvent(
            eventID: "00000000-0000-0000-0000-000000000071", sourceEventID: "telemetry-2")
        carried.trace = try W3CTraceContext(
            traceparent: "00-68e09f1d38623f1fb1c7e3f80754a346-9080318972528e6b-01")
        try await withSpan("test.delivery") { _ in
            _ = try await world.accept(carried)
        }
        let delivery = try #require(
            tracer.finishedSpans.first { $0.operationName == "test.delivery" })
        let linked = try #require(
            tracer.finishedSpans.first {
                $0.operationName == "world.event.accept"
                    && $0.attributes.get("world.event.id")
                        == .string("00000000-0000-0000-0000-000000000071")
            })
        #expect(linked.parentSpanID == delivery.spanID)
        #expect(linked.links.count == 1)
        #expect(
            linked.links.first?.attributes.get("world.link.reason")
                == .string("carried by the event"))
    }

    private static let receivedAt = Date(timeIntervalSince1970: 1_789_000_000)

    private func makeEvent(
        eventID: String,
        type: WorldEventType? = nil,
        sourceEventID: String
    ) throws -> WorldEventEnvelope {
        try WorldEventEnvelope(
            eventID: EventID(validating: eventID),
            type: type ?? WorldEventType(validating: "test.observed"),
            occurredAt: Date(timeIntervalSince1970: 1_788_999_000),
            source: EventSource(
                id: try SourceID(validating: "test:source"),
                kind: "test",
                sourceEventID: sourceEventID
            ),
            subjectIDs: [],
            epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: [:]
        )
    }

    private func makeFact(factID: FactID, event: WorldEventEnvelope) throws -> Fact {
        try Fact(
            factID: factID,
            subjectID: EntityID(validating: "place:workshop"),
            predicate: "test.last-event",
            value: .string(event.eventID.rawValue),
            epistemic: EpistemicState(type: .inferred, confidence: 1),
            validFrom: Self.receivedAt,
            derivedFrom: [.event(event.eventID)],
            producer: FactProducer(kind: "reducer", id: "test", version: "1")
        )
    }
}

private struct FixedWorldClock: WorldClock {
    let now: Instant

    func sleep(until deadline: Instant) async throws {}
}

private struct TestWorldReducer: WorldReducer {
    let eventTypes: Set<WorldEventType>
    private let operation: @Sendable (WorldEventEnvelope) throws -> WorldReduction

    init(
        eventTypes: Set<WorldEventType>,
        operation: @escaping @Sendable (WorldEventEnvelope) throws -> WorldReduction
    ) {
        self.eventTypes = eventTypes
        self.operation = operation
    }

    func reduce(_ event: WorldEventEnvelope) throws -> WorldReduction {
        return try operation(event)
    }
}

private enum TestWorldStoreError: Error {
    case factSaveFailed
    case markProcessedFailed
}

private actor TestWorldStore: WorldEventStore, WorldFactStore {
    private let blockFirstAppend: Bool
    private var failFirstFactSave: Bool
    private let failMarkAttempt: Int?
    private var acceptedByEventID: [EventID: WorldEventEnvelope] = [:]
    private var acceptedBySourceEvent: [String: WorldEventEnvelope] = [:]
    private var appendAttempts: [EventID] = []
    private var factsByID: [FactID: Fact] = [:]
    private var factInsertionOrder: [FactID] = []
    private var factSaveAttempts: [FactID] = []
    private var processedEventIDs: Set<EventID> = []
    private var firstAppendReleased = false
    private var markAttempts = 0
    private var nextSequence: Int64 = 1
    private var watchingScopes = false
    private var unscoped: [String] = []

    init(
        blockFirstAppend: Bool = false,
        failFirstFactSave: Bool = false,
        failMarkAttempt: Int? = nil
    ) {
        self.blockFirstAppend = blockFirstAppend
        self.failFirstFactSave = failFirstFactSave
        self.failMarkAttempt = failMarkAttempt
    }

    var appendAttemptCount: Int { appendAttempts.count }
    var appendedEventIDs: [EventID] { appendAttempts }
    var savedFactIDs: [FactID] { factInsertionOrder }
    func fact(_ factID: FactID) -> Fact? { factsByID[factID] }
    var factSaveAttemptIDs: [FactID] { factSaveAttempts }
    var processedEventIDsSnapshot: Set<EventID> { processedEventIDs }
    /// The store calls made, since `watchScopes()`, outside a database span sample (#347).
    var unscopedCalls: [String] { unscoped }

    func watchScopes() { watchingScopes = true }

    private func note(_ call: String) {
        if watchingScopes, !WorldDatabaseTracing.isScoped { unscoped.append(call) }
    }

    func append(_ event: WorldEventEnvelope, receivedAt: Date) async throws -> EventAppendResult {
        note("append")
        appendAttempts.append(event.eventID)
        if blockFirstAppend, appendAttempts.count == 1 {
            while !firstAppendReleased {
                await Task.yield()
            }
        }

        if let existing = acceptedByEventID[event.eventID] {
            return .duplicateEvent(existing)
        }
        if let sourceEventID = event.source.sourceEventID,
            let existing = acceptedBySourceEvent[sourceKey(event.source.id, sourceEventID)]
        {
            return .duplicateSourceEvent(existing)
        }

        var accepted = event
        accepted.receivedAt = receivedAt
        accepted.worldSequence = nextSequence
        nextSequence += 1
        acceptedByEventID[accepted.eventID] = accepted
        if let sourceEventID = accepted.source.sourceEventID {
            acceptedBySourceEvent[sourceKey(accepted.source.id, sourceEventID)] = accepted
        }
        return .inserted(accepted)
    }

    func save(_ fact: Fact) async throws {
        note("save")
        if failFirstFactSave {
            failFirstFactSave = false
            throw TestWorldStoreError.factSaveFailed
        }
        factSaveAttempts.append(fact.factID)
        if factsByID[fact.factID] == nil {
            factInsertionOrder.append(fact.factID)
        }
        factsByID[fact.factID] = fact
    }

    func supersede(by fact: Fact) {
        note("supersede")
        for (id, existing) in factsByID
        where existing.subjectID == fact.subjectID && existing.predicate == fact.predicate
            && id != fact.factID && existing.supersededBy == nil
        {
            factsByID[id]?.validTo = max(existing.validFrom, fact.validFrom)
            factsByID[id]?.supersededBy = fact.factID
        }
    }

    func currentFacts(subjectID: EntityID?, at now: Date) -> [Fact] {
        note("currentFacts")
        return factInsertionOrder.compactMap { factsByID[$0] }.filter {
            (subjectID == nil || $0.subjectID == subjectID) && $0.supersededBy == nil
                && ($0.validTo.map { $0 > now } ?? true)
        }
    }

    func isProcessed(eventID: EventID) -> Bool {
        note("isProcessed")
        return processedEventIDs.contains(eventID)
    }

    /// As the TTL on `event_processing` does, or a crash before the marker was written.
    func forgetProcessed(_ eventID: EventID) {
        processedEventIDs.remove(eventID)
    }

    func markProcessed(eventID: EventID, processedAt: Date) throws {
        note("markProcessed")
        markAttempts += 1
        if markAttempts == failMarkAttempt {
            throw TestWorldStoreError.markProcessedFailed
        }
        processedEventIDs.insert(eventID)
    }

    func releaseFirstAppend() {
        firstAppendReleased = true
    }

    private func sourceKey(_ sourceID: SourceID, _ sourceEventID: String) -> String {
        "\(sourceID.rawValue):\(sourceEventID)"
    }
}
