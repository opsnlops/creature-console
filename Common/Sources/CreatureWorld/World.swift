import Foundation
import Metrics
import Observability
import Tracing
import WorldCore

enum WorldEventDisposition: String, Equatable, Sendable {
    case accepted
    case duplicateEvent = "duplicate_event"
    case duplicateSourceEvent = "duplicate_source_event"
    /// A game event the World is holding for April's TV (#288): it is taken in when the hold
    /// ends.
    case held
}

struct WorldEventAcceptance: Equatable, Sendable {
    let disposition: WorldEventDisposition
    let event: WorldEventEnvelope
}

struct WorldLimits: Equatable, Sendable {
    static let `default` = WorldLimits()

    let maximumPendingAcceptances: Int
    let maximumDerivedEventsPerAcceptance: Int
    let maximumSubscriptions: Int
    let subscriptionBufferCapacity: Int

    init(
        maximumPendingAcceptances: Int = 1_024,
        maximumDerivedEventsPerAcceptance: Int = 1_024,
        maximumSubscriptions: Int = 256,
        subscriptionBufferCapacity: Int = 256
    ) {
        precondition(maximumPendingAcceptances > 0)
        precondition(maximumDerivedEventsPerAcceptance >= 0)
        precondition(maximumSubscriptions > 0)
        precondition(subscriptionBufferCapacity > 0)
        self.maximumPendingAcceptances = maximumPendingAcceptances
        self.maximumDerivedEventsPerAcceptance = maximumDerivedEventsPerAcceptance
        self.maximumSubscriptions = maximumSubscriptions
        self.subscriptionBufferCapacity = subscriptionBufferCapacity
    }
}

enum WorldProcessingError: Error, Equatable, LocalizedError, Sendable {
    case queueFull(limit: Int)
    case derivedEventLimitExceeded(limit: Int)
    case missingRootAcceptance

    var errorDescription: String? {
        switch self {
        case .queueFull(let limit):
            "Creature World event queue is full (limit: \(limit))"
        case .derivedEventLimitExceeded(let limit):
            "A causal event batch exceeded the derived-event limit (limit: \(limit))"
        case .missingRootAcceptance:
            "Creature World processing completed without a root event acceptance"
        }
    }
}

enum WorldSubscriptionError: Error, Equatable, LocalizedError, Sendable {
    case subscriptionLimitReached(limit: Int)
    case fellBehind(bufferCapacity: Int)

    var errorDescription: String? {
        switch self {
        case .subscriptionLimitReached(let limit):
            "Creature World subscription limit reached (limit: \(limit))"
        case .fellBehind(let bufferCapacity):
            "World subscription fell behind its delta buffer (capacity: \(bufferCapacity)); reconnect and request a fresh snapshot"
        }
    }
}

typealias WorldDeltaStream = AsyncThrowingStream<WorldDelta, any Error>

actor World {
    private let limits: WorldLimits
    private let processor: WorldEventProcessor
    private let reducers: [any WorldReducer]
    private let telemetry: WorldTelemetry
    private var pendingEventCountStorage = 0
    private var publishedDeltaCountStorage = 0
    private var processingTail: Task<Void, Never>?
    private var subscribers: [UUID: WorldDeltaStream.Continuation] = [:]

    init(
        eventStore: any WorldEventStore,
        factStore: any WorldFactStore,
        reducers: [any WorldReducer],
        clock: any WorldClock = SystemWorldClock(),
        limits: WorldLimits = .default
    ) {
        let telemetry = WorldTelemetry()
        self.limits = limits
        self.processor = WorldEventProcessor(
            eventStore: eventStore,
            factStore: factStore,
            clock: clock,
            maximumDerivedEvents: limits.maximumDerivedEventsPerAcceptance,
            telemetry: telemetry
        )
        self.reducers = reducers
        self.telemetry = telemetry
    }

    var pendingEventCount: Int {
        pendingEventCountStorage
    }

    var publishedDeltaCount: Int {
        publishedDeltaCountStorage
    }

    func accept(_ event: WorldEventEnvelope) async throws -> WorldEventAcceptance {
        return try await withSpan("world.event.accept") { span in
            Self.setEventAttributes(on: span, event: event)
            Self.linkCarriedTrace(of: event, to: span)
            telemetry.receivedCounter.increment()
            try Task.checkCancellation()
            guard pendingEventCountStorage < limits.maximumPendingAcceptances else {
                span.attributes["world.event.disposition"] = "rejected"
                span.attributes["world.rejection.reason"] = "queue_full"
                telemetry.rejectedCounter.increment()
                throw WorldProcessingError.queueFull(limit: limits.maximumPendingAcceptances)
            }

            let previous = processingTail
            let processor = self.processor
            pendingEventCountStorage += 1
            telemetry.queueDepthGauge.record(pendingEventCountStorage)

            // @concurrent keeps persistence and reducer orchestration off the actor while Task
            // still inherits the acceptance span's task-local trace context.
            let work = Task { @concurrent in
                if let previous {
                    await previous.value
                }

                do {
                    let acceptance = try await processor.process(
                        event,
                        reduce: { acceptedEvent in
                            try await self.reduce(acceptedEvent)
                        },
                        publish: { deltas in
                            await self.publish(deltas)
                        }
                    )
                    await self.processingFinished()
                    return acceptance
                } catch {
                    await self.processingFinished()
                    throw error
                }
            }
            processingTail = Task {
                _ = try? await work.value
            }

            let acceptance = try await work.value
            span.attributes["world.event.disposition"] = acceptance.disposition.rawValue
            if let sequence = acceptance.event.worldSequence {
                span.attributes["world.sequence"] = sequence
            }
            return acceptance
        }
    }

    func subscribe() throws -> WorldDeltaStream {
        guard subscribers.count < limits.maximumSubscriptions else {
            telemetry.subscriptionRejectionsCounter.increment()
            throw WorldSubscriptionError.subscriptionLimitReached(
                limit: limits.maximumSubscriptions
            )
        }
        let subscriptionID = UUID()
        let capacity = limits.subscriptionBufferCapacity
        return WorldDeltaStream(bufferingPolicy: .bufferingOldest(capacity)) { continuation in
            subscribers[subscriptionID] = continuation
            continuation.onTermination = { @Sendable [weak self] _ in
                Task {
                    await self?.removeSubscriber(subscriptionID)
                }
            }
        }
    }

    func closeSubscriptions(error: WorldAPIError) {
        for continuation in subscribers.values {
            continuation.finish(throwing: error)
        }
        subscribers.removeAll()
    }

    func finishSubscriptions() {
        for continuation in subscribers.values {
            continuation.finish()
        }
        subscribers.removeAll()
    }

    /// An event may carry the trace it was made in - a Bridge poll, stamped as the fact left
    /// for the outbox - and arrive in another: the HTTP request that delivered a batch. The
    /// acceptance is linked to the carried trace, not parented under it, since one delivery
    /// holds facts from many polls; Honeycomb then walks from a Bridge poll to the world's
    /// handling of each fact it cast (#213). A trace the acceptance already belongs to - an
    /// utterance, a bird's turn - needs no link.
    static func linkCarriedTrace(of event: WorldEventEnvelope, to span: any Span) {
        guard let carried = event.trace,
            let carriedID = traceID(ofTraceparent: carried.traceparent)
        else { return }
        let current = currentTraceHeaders()["traceparent"].flatMap(traceID(ofTraceparent:))
        guard carriedID != current else { return }
        span.addLink(
            SpanLink(
                context: serviceContext(
                    traceparent: carried.traceparent, tracestate: carried.tracestate),
                attributes: ["world.link.reason": "carried by the event"]))
    }

    fileprivate static func setEventAttributes(on span: any Span, event: WorldEventEnvelope) {
        span.attributes["world.event.id"] = event.eventID.rawValue
        span.attributes["world.event.type"] = event.type.rawValue
        span.attributes["world.source.id"] = event.source.id.rawValue
    }

    private func processingFinished() {
        pendingEventCountStorage -= 1
        telemetry.queueDepthGauge.record(pendingEventCountStorage)
    }

    private func reduce(_ event: WorldEventEnvelope) throws -> WorldReduction {
        var combinedReduction = WorldReduction()
        for reducer in reducers where reducer.eventTypes.contains(event.type) {
            let reduction = try reducer.reduce(event)
            combinedReduction.changedFacts.append(contentsOf: reduction.changedFacts)
            combinedReduction.derivedEvents.append(contentsOf: reduction.derivedEvents)
            combinedReduction.retractions.append(contentsOf: reduction.retractions)
        }
        return combinedReduction
    }

    private func publish(_ deltas: [WorldDelta]) {
        for delta in deltas {
            publishedDeltaCountStorage += 1
            var terminatedSubscriptions: [UUID] = []
            for (subscriptionID, continuation) in subscribers {
                switch continuation.yield(delta) {
                case .enqueued:
                    break
                case .dropped:
                    telemetry.subscriptionDropsCounter.increment()
                    continuation.finish(
                        throwing: WorldSubscriptionError.fellBehind(
                            bufferCapacity: limits.subscriptionBufferCapacity
                        )
                    )
                    terminatedSubscriptions.append(subscriptionID)
                case .terminated:
                    terminatedSubscriptions.append(subscriptionID)
                @unknown default:
                    terminatedSubscriptions.append(subscriptionID)
                }
            }
            for subscriptionID in terminatedSubscriptions {
                subscribers.removeValue(forKey: subscriptionID)
            }
        }
    }

    private func removeSubscriber(_ subscriptionID: UUID) {
        subscribers.removeValue(forKey: subscriptionID)
    }
}

private struct ProcessedWorldEvent: Sendable {
    let event: WorldEventEnvelope
    let changedFacts: [Fact]
}

private struct WorldEventProcessor: Sendable {
    let eventStore: any WorldEventStore
    let factStore: any WorldFactStore
    let clock: any WorldClock
    let maximumDerivedEvents: Int
    let telemetry: WorldTelemetry

    /// Whether a duplicate was reduced already: its marker says so, or it arrived longer ago
    /// than a marker lives, so the marker expired, not the processing. A duplicate with no
    /// marker is otherwise an event appended and never reduced, and is reduced now. Without the
    /// age, the same events sent again after a week - the World's startup announcements on every
    /// restart, the house's snapshot of a person after its own restart - were reduced again,
    /// laying their first day's facts over newer ones. On 2026-10-22 April's observed presence
    /// became the 13 September assumption at a deploy (#259).
    private func wasProcessed(
        _ event: WorldEventEnvelope, at now: Date, databaseSpans: DatabaseSpanSample
    ) async throws -> Bool {
        if let receivedAt = event.receivedAt,
            now.timeIntervalSince(receivedAt) >= eventStore.processingRetention
        {
            return true
        }
        let eventStore = self.eventStore
        let eventID = event.eventID
        return try await databaseSpans.run { try await eventStore.isProcessed(eventID: eventID) }
    }

    func process(
        _ rootEvent: WorldEventEnvelope,
        reduce: @escaping @Sendable (WorldEventEnvelope) async throws -> WorldReduction,
        publish: @escaping @Sendable ([WorldDelta]) async -> Void
    ) async throws -> WorldEventAcceptance {
        // Every database call of this run, the root event's and its descendants', is recorded or
        // dropped together (#347).
        let databaseSpans = DatabaseSpanSample.draw()
        let eventStore = self.eventStore
        let factStore = self.factStore
        do {
            var pendingEvents = [rootEvent]
            var nextEventIndex = 0
            var derivedEventCount = 0
            var rootAcceptance: WorldEventAcceptance?
            var processedEvents: [ProcessedWorldEvent] = []

            while nextEventIndex < pendingEvents.count {
                let proposedEvent = pendingEvents[nextEventIndex]
                nextEventIndex += 1
                let receivedAt = await clock.now
                let appendResult = try await databaseSpans.run {
                    try await eventStore.append(proposedEvent, receivedAt: receivedAt)
                }
                let acceptance = WorldEventAcceptance(appendResult)
                if rootAcceptance == nil {
                    rootAcceptance = acceptance
                    record(disposition: acceptance.disposition)
                }

                let acceptedEvent = acceptance.event
                if acceptance.disposition != .accepted,
                    try await wasProcessed(
                        acceptedEvent, at: receivedAt, databaseSpans: databaseSpans)
                {
                    continue
                }

                let reduction = try await withSpan("world.event.process") { span in
                    World.setEventAttributes(on: span, event: acceptedEvent)
                    span.attributes["world.event.database_spans"] = databaseSpans.kept
                    if let sequence = acceptedEvent.worldSequence {
                        span.attributes["world.sequence"] = sequence
                    }
                    if let acceptedAt = acceptedEvent.receivedAt {
                        let lag = max(
                            0,
                            acceptedAt.timeIntervalSince(acceptedEvent.occurredAt) * 1_000
                        )
                        span.attributes["world.event_lag_ms"] = lag
                        telemetry.eventLagTimer.recordMilliseconds(Int64(lag.rounded()))
                    }
                    var reduction = try await reduce(acceptedEvent)
                    for fact in reduction.changedFacts {
                        // One current value per subject and predicate: the newer fact closes
                        // the older, and the older points at what replaced it.
                        try await databaseSpans.run {
                            try await factStore.supersede(by: fact)
                            try await factStore.save(fact)
                        }
                    }
                    // What the event made moot, found in the store and ended the same way, so
                    // they leave the deltas like any other change.
                    for retraction in reduction.retractions {
                        let subjectID = retraction.subjectID
                        let occurredAt = acceptedEvent.occurredAt
                        let moot = try await databaseSpans.run {
                            try await factStore.currentFacts(subjectID: subjectID, at: occurredAt)
                        }.filter { retraction.ends($0, by: acceptedEvent) }
                        for old in moot {
                            let gone = try retraction.ending(old, by: acceptedEvent)
                            try await databaseSpans.run {
                                try await factStore.supersede(by: gone)
                                try await factStore.save(gone)
                            }
                            reduction.changedFacts.append(gone)
                        }
                    }
                    return reduction
                }
                derivedEventCount += reduction.derivedEvents.count
                guard derivedEventCount <= maximumDerivedEvents else {
                    throw WorldProcessingError.derivedEventLimitExceeded(
                        limit: maximumDerivedEvents
                    )
                }
                pendingEvents.append(
                    contentsOf: reduction.derivedEvents.map {
                        $0.caused(by: acceptedEvent.eventID)
                    }
                )
                processedEvents.append(
                    ProcessedWorldEvent(
                        event: acceptedEvent,
                        changedFacts: reduction.changedFacts
                    )
                )
            }

            guard let rootAcceptance else {
                throw WorldProcessingError.missingRootAcceptance
            }

            // Deltas are at-least-once. Publishing before the completion markers prevents a
            // partial marker write from permanently hiding an already-produced descendant delta.
            await publish(
                processedEvents.map {
                    WorldDelta(event: $0.event, changedFacts: $0.changedFacts)
                }
            )

            // Mark descendants first. If a write fails, retrying the still-unmarked root safely
            // regenerates the batch while already-complete descendants remain idempotent.
            let processedAt = await clock.now
            for processedEvent in processedEvents.reversed() {
                let eventID = processedEvent.event.eventID
                try await databaseSpans.run {
                    try await eventStore.markProcessed(eventID: eventID, processedAt: processedAt)
                }
            }
            telemetry.processedCounter.increment(by: processedEvents.count)
            return rootAcceptance
        } catch {
            telemetry.processingFailuresCounter.increment()
            throw error
        }
    }

    private func record(disposition: WorldEventDisposition) {
        switch disposition {
        case .accepted:
            telemetry.acceptedCounter.increment()
        case .duplicateEvent:
            telemetry.duplicateEventCounter.increment()
        case .duplicateSourceEvent:
            telemetry.duplicateSourceEventCounter.increment()
        case .held:
            // Held at the door (#288), never by the World itself; counted when released.
            break
        }
    }
}

private struct WorldTelemetry: Sendable {
    let receivedCounter = Counter(label: "creature_world.events.received")
    let acceptedCounter = Counter(label: "creature_world.events.accepted")
    let rejectedCounter = Counter(label: "creature_world.events.rejected")
    let duplicateEventCounter = Counter(
        label: "creature_world.events.duplicate",
        dimensions: [("reason", "event_id")]
    )
    let duplicateSourceEventCounter = Counter(
        label: "creature_world.events.duplicate",
        dimensions: [("reason", "source_event_id")]
    )
    let processedCounter = Counter(label: "creature_world.events.processed")
    let processingFailuresCounter = Counter(label: "creature_world.events.processing_failures")
    let subscriptionRejectionsCounter = Counter(label: "creature_world.subscriptions.rejected")
    let subscriptionDropsCounter = Counter(label: "creature_world.subscriptions.dropped")
    let queueDepthGauge = Gauge(label: "creature_world.queue.depth")
    let eventLagTimer = Metrics.Timer(label: "creature_world.event.lag")
}

extension WorldEventAcceptance {
    fileprivate init(_ result: EventAppendResult) {
        switch result {
        case .inserted(let event):
            self.init(disposition: .accepted, event: event)
        case .duplicateEvent(let event):
            self.init(disposition: .duplicateEvent, event: event)
        case .duplicateSourceEvent(let event):
            self.init(disposition: .duplicateSourceEvent, event: event)
        }
    }
}

extension WorldEventEnvelope {
    fileprivate func caused(by eventID: EventID) -> WorldEventEnvelope {
        var event = self
        let cause = ProvenanceReference.event(eventID)
        if !event.causedBy.contains(cause) {
            event.causedBy.append(cause)
        }
        return event
    }
}
