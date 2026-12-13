import Foundation
import HTTPTypes
import Hummingbird
import Logging
import Observability
import ServiceLifecycle
import Tracing
import WorldCore

struct WorldHTTPAPI: Sendable {
    let configuration: CreatureWorldConfiguration
    let service: any WorldApplicationService
    let conversationService: any ConversationApplicationService
    let characterSessionService: any CharacterSessionApplicationService
    let sceneService: any SceneApplicationService
    let limits: WorldAPIConfiguration
    let concurrencyLimiter: WorldAPIConcurrencyLimiter
    let logger: Logger

    init(
        configuration: CreatureWorldConfiguration,
        service: any WorldApplicationService,
        conversationService: any ConversationApplicationService,
        characterSessionService: any CharacterSessionApplicationService =
            UnavailableCharacterSessionApplicationService(),
        sceneService: any SceneApplicationService = UnavailableSceneApplicationService(),
        limits: WorldAPIConfiguration = .default,
        logger: Logger = Logger(label: "creature-world.api")
    ) {
        self.logger = logger
        self.configuration = configuration
        self.service = service
        self.conversationService = conversationService
        self.characterSessionService = characterSessionService
        self.sceneService = sceneService
        self.limits = limits
        self.concurrencyLimiter = WorldAPIConcurrencyLimiter(
            limit: limits.maximumConcurrentRequests
        )
    }

    func addHeartbeatRoute(to router: RouterGroup<BasicRequestContext>) {
        router.post("v1/characters/:characterID/heartbeat") { request, context in
            let id = header(HeartbeatTrace.header, from: request).flatMap(UUID.init(uuidString:))
            let trace = HeartbeatTrace(id: id ?? UUID())
            let name = context.endpointPath ?? "character.session.heartbeat"
            // Ignore malformed telemetry headers. An unsampled parent must never
            // prevent a failed renewal from being recorded.
            let parent: ServiceContext
            if let incoming = try? traceContext(from: request), incoming.isSampled {
                parent = serviceContext(
                    traceparent: incoming.traceparent, tracestate: incoming.tracestate)
            } else {
                parent = .topLevel
            }
            let span = trace.sampled ? startSpan(name, context: parent, ofKind: .server) : nil
            var character: String?
            var failure: (any Error)?
            let response = await respond(onError: { failure = $0 }) {
                try requireJSON(request)
                let characterID = try characterID(from: context)
                character = characterID.rawValue
                return try await execute {
                    let reference = try await decode(
                        CharacterSessionReference.self, from: request,
                        maximumBytes: limits.maximumBodyBytes)
                    let session = try await trace.withDatabaseTracing(serverSpan: span) {
                        try await characterSessionService.heartbeat(characterID, reference)
                    }
                    return try jsonResponse(session, status: .ok)
                }
            }
            trace.finish(
                name: name, kind: .server, character: character, status: response.status.code,
                error: failure, parent: parent, existing: span)
            return response
        }
    }

    func addRoutes(to router: RouterGroup<BasicRequestContext>) {
        router.post("v1/conversations/:conversationID/utterances") { request, context in
            await respond {
                try requireJSON(request)
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                return try await execute {
                    var utterance = try await decode(
                        PersonUtterance.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    guard utterance.conversationID == conversationID else {
                        throw WorldAPIError.conversationIdentityMismatch
                    }
                    // April's words arrive under the gateway's trace; carrying it on the
                    // utterance lets the percept, the mind, and Beaky's reply all join it.
                    if utterance.trace == nil {
                        utterance.trace = try traceContext(from: request)
                    }
                    let result = try await conversationService.ingest(utterance)
                    let status: HTTPResponse.Status =
                        result.disposition == .accepted ? .accepted : .ok
                    return try jsonResponse(result, status: status)
                }
            }
        }

        router.post("v1/conversations/:conversationID/responses") { request, context in
            await respond {
                try requireJSON(request)
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                return try await execute {
                    var intent = try await decode(
                        CharacterUtteranceIntent.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    guard intent.conversationID == conversationID else {
                        throw WorldAPIError.conversationIdentityMismatch
                    }
                    if intent.trace == nil {
                        intent.trace = try traceContext(from: request)
                    }
                    let result = try await conversationService.respond(intent)
                    let status: HTTPResponse.Status =
                        result.disposition == .accepted ? .accepted : .ok
                    return try jsonResponse(result, status: status)
                }
            }
        }

        router.post("v1/conversations/:conversationID/stage") { request, context in
            await respond {
                try requireJSON(request)
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                return try await execute {
                    let stageRequest = try await decode(
                        CharacterStageRequest.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    return try jsonResponse(
                        await conversationService.stage(stageRequest, in: conversationID),
                        status: .ok
                    )
                }
            }
        }

        router.post("v1/conversations/:conversationID/performances") { request, context in
            await respond {
                try requireJSON(request)
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                return try await execute {
                    var performance = try await decode(
                        CharacterPerformance.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    guard performance.intent.conversationID == conversationID else {
                        throw WorldAPIError.conversationIdentityMismatch
                    }
                    if performance.intent.trace == nil {
                        performance.intent.trace = try traceContext(from: request)
                    }
                    let result = try await conversationService.perform(
                        performance, in: conversationID)
                    let status: HTTPResponse.Status =
                        result.disposition == .accepted ? .accepted : .ok
                    return try jsonResponse(result, status: status)
                }
            }
        }

        router.post("v1/characters/:characterID/login") { request, context in
            await respond {
                try requireJSON(request)
                let characterID = try characterID(from: context)
                return try await execute {
                    let login = try await decode(
                        CharacterLoginRequest.self, from: request,
                        maximumBytes: limits.maximumBodyBytes)
                    let result = try await characterSessionService.login(characterID, login)
                    return try jsonResponse(
                        result,
                        status: result.disposition == .loggedInElsewhere ? .conflict : .ok
                    )
                }
            }
        }

        router.post("v1/characters/:characterID/logout") { request, context in
            await respond {
                try requireJSON(request)
                let characterID = try characterID(from: context)
                return try await execute {
                    let reference = try await decode(
                        CharacterSessionReference.self, from: request,
                        maximumBytes: limits.maximumBodyBytes)
                    return try jsonResponse(
                        await characterSessionService.logout(characterID, reference),
                        status: .ok)
                }
            }
        }

        // What one bird remembers, on any subject - its own, newest first.
        router.get("v1/characters/:characterID/memories") { request, context in
            await respond {
                let characterID = try characterID(from: context)
                let limit = min(
                    max(request.uri.queryParameters["limit"].flatMap { Int($0) } ?? 200, 1), 500)
                return try await execute {
                    try jsonResponse(
                        WorldFactPage(
                            facts: try await service.memories(of: characterID, limit: limit),
                            nextFactID: nil, hasMore: false))
                }
            }
        }

        router.get("v1/characters") { _, _ in
            await respond {
                try await execute {
                    try jsonResponse(
                        CharacterSessionPage(
                            sessions: await characterSessionService.characterSessions()),
                        status: .ok)
                }
            }
        }

        router.post("v1/scenes/:sceneID/turns") { request, context in
            await respond {
                try requireJSON(request)
                let sceneID = try sceneID(from: context)
                return try await execute {
                    var submission = try await decode(
                        SceneTurnSubmission.self, from: request,
                        maximumBytes: limits.maximumBodyBytes)
                    if submission.trace == nil {
                        submission.trace = try traceContext(from: request)
                    }
                    let result = try await sceneService.submitSceneTurn(submission, to: sceneID)
                    let status: HTTPResponse.Status =
                        switch result.disposition {
                        case .accepted: .accepted
                        case .duplicate: .ok
                        case .notYourTurn: .conflict
                        }
                    return try jsonResponse(result, status: status)
                }
            }
        }

        router.get("v1/scenes/:sceneID") { _, context in
            await respond {
                let sceneID = try sceneID(from: context)
                return try await execute {
                    guard let scene = try await sceneService.scene(id: sceneID) else {
                        return try jsonResponse(
                            WorldAPIErrorResponse(error: "not_found", message: "No such scene"),
                            status: .notFound)
                    }
                    return try jsonResponse(scene, status: .ok)
                }
            }
        }

        router.get("v1/scenes") { request, _ in
            await respond {
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(
                        ScenePage(scenes: await sceneService.recentScenes(limit: limit)),
                        status: .ok)
                }
            }
        }

        router.get("v1/conversations/:conversationID/items") { request, context in
            await respond {
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                let parameters = request.uri.queryParameters
                let page = try ConversationPageRequest(
                    after: parameters["after_item_id"].map(String.init),
                    before: parameters["before_item_id"].map(String.init),
                    order: parameters["order"].map(String.init)
                )
                let limit = try pageLimit(request)
                return try await execute {
                    switch page {
                    case .forward(let after):
                        try jsonResponse(
                            await conversationService.conversationItems(
                                in: conversationID,
                                after: after,
                                limit: limit
                            )
                        )
                    case .backward(let before):
                        try jsonResponse(
                            await conversationService.conversationHistory(
                                in: conversationID,
                                before: before,
                                limit: limit
                            )
                        )
                    }
                }
            }
        }

        router.get("v1/conversations/:conversationID/deliveries") { request, context in
            await respond {
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                let after = try request.uri.queryParameters["after_response_id"].map {
                    try ResponseID(validating: String($0))
                }
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(
                        await conversationService.deliveries(
                            in: conversationID,
                            after: after,
                            limit: limit
                        )
                    )
                }
            }
        }

        router.get("v1/conversations/:conversationID/stream") { request, context in
            await respond {
                try validateOrigin(request)
                guard let rawConversationID = context.parameters.get("conversationID") else {
                    throw WorldAPIError.invalidQuery(name: "conversation_id")
                }
                let conversationID = try ConversationID(validating: rawConversationID)
                let stream = try await execute {
                    try await conversationService.subscribe(to: conversationID)
                }
                var headers: HTTPFields = [
                    .contentType: "text/event-stream; charset=utf-8",
                    .cacheControl: "no-cache",
                ]
                headers[HTTPField.Name("x-accel-buffering")!] = "no"
                return Response(
                    status: .ok,
                    headers: headers,
                    body: ResponseBody { writer in
                        await withGracefulShutdownHandler {
                            await writeConversationStream(
                                conversationID: conversationID,
                                stream: stream,
                                writer: &writer
                            )
                        } onGracefulShutdown: {
                            Task {
                                await conversationService.finishConversationSubscriptions()
                            }
                        }
                    }
                )
            }
        }

        router.post("v1/events") { request, _ in
            await respond {
                try requireJSON(request)
                return try await execute {
                    var event = try await decode(
                        WorldEventEnvelope.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    try applyTraceHeaders(from: request, to: &event)
                    let acceptance = try await service.accept(event)
                    let status: HTTPResponse.Status =
                        acceptance.disposition == .accepted ? .accepted : .ok
                    return try jsonResponse(
                        WorldEventAcceptanceResponse(acceptance),
                        status: status
                    )
                }
            }
        }

        router.post("v1/events:batch") { request, _ in
            await respond {
                try requireJSON(request)
                return try await execute {
                    let batch = try await decode(
                        WorldEventBatchRequest.self,
                        from: request,
                        maximumBytes: limits.maximumBodyBytes
                    )
                    guard batch.events.count <= limits.maximumBatchSize else {
                        throw WorldAPIError.batchTooLarge(limit: limits.maximumBatchSize)
                    }
                    var results: [WorldEventAcceptanceResponse] = []
                    results.reserveCapacity(batch.events.count)
                    for proposedEvent in batch.events {
                        var event = proposedEvent
                        try applyTraceHeaders(from: request, to: &event)
                        results.append(
                            WorldEventAcceptanceResponse(try await service.accept(event))
                        )
                    }
                    return try jsonResponse(WorldEventBatchResponse(results: results))
                }
            }
        }

        router.get("v1/events") { request, _ in
            await respond {
                let afterSequence = try nonnegativeInt64Query(
                    "after_sequence",
                    request: request,
                    default: 0
                )
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(
                        await service.events(after: afterSequence, limit: limit)
                    )
                }
            }
        }

        router.get("v1/facts") { request, _ in
            await respond {
                let subjectID = try request.uri.queryParameters["subject_id"].map {
                    try EntityID(validating: String($0))
                }
                let after = try request.uri.queryParameters["after_fact_id"].map {
                    try FactID(validating: String($0))
                }
                let predicatePrefix = try request.uri.queryParameters["predicate_prefix"].map {
                    let prefix = String($0)
                    guard !prefix.isEmpty, prefix.count <= 120 else {
                        throw WorldAPIError.invalidQuery(name: "predicate_prefix")
                    }
                    return prefix
                }
                // By who said it: `origin_prefix=mind:` is everything the birds kept (#229).
                let originPrefix = try request.uri.queryParameters["origin_prefix"].map {
                    let prefix = String($0)
                    guard !prefix.isEmpty, prefix.count <= 120 else {
                        throw WorldAPIError.invalidQuery(name: "origin_prefix")
                    }
                    return prefix
                }
                let limit = try pageLimit(request)
                let room = try roomOnly(request)
                return try await execute {
                    if let originPrefix {
                        guard subjectID == nil, predicatePrefix == nil else {
                            throw WorldAPIError.invalidQuery(name: "origin_prefix")
                        }
                        return try jsonResponse(
                            await service.currentFacts(
                                originPrefix: originPrefix, after: after, limit: limit
                            ).heard(roomOnly: room))
                    }
                    return try jsonResponse(
                        await service.currentFacts(
                            subjectID: subjectID,
                            predicatePrefix: predicatePrefix,
                            after: after,
                            limit: limit
                        ).heard(roomOnly: room))
                }
            }
        }

        // Exactly what a mind would be handed right now - the page (#231) - with the words of
        // the moment, as April's question would bring them: the World Viewer's Page.
        router.get("v1/characters/:characterID/perspective") { request, context in
            await respond {
                let characterID = try characterID(from: context)
                let words = request.uri.queryParameters["mentioned_in"].map(String.init)
                guard (words?.count ?? 0) <= 2_000 else {
                    throw WorldAPIError.invalidQuery(name: "mentioned_in")
                }
                return try await execute {
                    try jsonResponse(
                        await service.perspective(of: characterID, mentionedIn: words))
                }
            }
        }

        // The librarian's nights, newest first: what each night proposed for the record.
        router.get("v1/filings") { request, _ in
            await respond {
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(WorldFilingPage(events: await service.filings(limit: limit)))
                }
            }
        }

        // One night's filing, each item held against the record now (#229, Ship 2): the
        // Viewer's checkboxes start from this.
        router.get("v1/filings/:filingID/review") { _, context in
            await respond {
                let filing = try filingID(from: context)
                return try await execute {
                    guard let review = try await service.filingReview(filing) else {
                        return try jsonResponse(
                            WorldAPIErrorResponse(error: "not_found", message: "No such filing"),
                            status: .notFound)
                    }
                    return try jsonResponse(review)
                }
            }
        }

        // The ids that may be filed as the wrong kind: every person nobody named a person.
        router.get("v1/librarian/kind-candidates") { _, _ in
            await respond {
                try await execute { try jsonResponse(await service.kindCandidates()) }
            }
        }

        // Who decides that April is asking the house for a scene, and the scenes a mind may
        // ask for (#240).
        router.get("v1/house/asks") { _, _ in
            await respond {
                try await execute { try jsonResponse(await service.houseAsks()) }
            }
        }

        // What each of the house's scenes is, and whether a bird may ask for it (#241).
        router.get("v1/house/scenes") { _, _ in
            await respond {
                try await execute { try jsonResponse(await service.houseScenes()) }
            }
        }

        router.put("v1/house/scenes/:scene") { request, context in
            await respond {
                try requireJSON(request)
                guard let raw = context.parameters.get("scene"),
                    let name = raw.removingPercentEncoding, !name.isEmpty, name.count <= 120
                else { throw WorldAPIError.invalidQuery(name: "scene") }
                let update = try await decode(
                    HouseSceneUpdate.self, from: request, maximumBytes: limits.maximumBodyBytes)
                guard update.description.count <= 500 else {
                    throw WorldAPIError.invalidQuery(name: "description")
                }
                return try await execute {
                    try jsonResponse(await service.setHouseScene(name, update))
                }
            }
        }

        // April moves a place she taught, on the Viewer's map: it stays where she puts it
        // (#258). A Wizard's alone, and only a place the world has pinned.
        router.put("v1/places/:place/pin") { request, context in
            await respond {
                try requireJSON(request)
                guard let raw = context.parameters.get("place"),
                    let place = raw.removingPercentEncoding.flatMap(EntityID.init(rawValue:)),
                    place.rawValue.hasPrefix("place:")
                else { throw WorldAPIError.invalidQuery(name: "place") }
                let placement = try await decode(
                    PlacePlacement.self, from: request, maximumBytes: limits.maximumBodyBytes)
                guard placement.isValid else {
                    throw WorldAPIError.invalidQuery(name: "placement")
                }
                guard placement.placedBy.hasPrefix("wizard:"),
                    (try? SourceID(validating: placement.placedBy)) != nil
                else { throw WorldAPIError.invalidQuery(name: "placed_by") }
                return try await execute {
                    guard let acceptance = try await service.pinPlace(place, placement) else {
                        return try jsonResponse(
                            WorldAPIErrorResponse(
                                error: "not_found", message: "No such taught place"),
                            status: .notFound)
                    }
                    return try jsonResponse(WorldEventAcceptanceResponse(acceptance))
                }
            }
        }

        // April's checked items, applied where they still stand: each item's outcome.
        router.post("v1/filings/:filingID/apply") { request, context in
            await respond {
                try requireJSON(request)
                let filing = try filingID(from: context)
                let selection = try await decode(
                    FilingSelection.self, from: request, maximumBytes: limits.maximumBodyBytes)
                return try await execute {
                    guard let result = try await service.applyFiling(filing, selection) else {
                        return try jsonResponse(
                            WorldAPIErrorResponse(error: "not_found", message: "No such filing"),
                            status: .notFound)
                    }
                    return try jsonResponse(result)
                }
            }
        }

        // What the minds kept that a later keeping replaced, since a moment: the librarian
        // folds these back in.
        router.get("v1/facts/overwritten") { request, _ in
            await respond {
                guard let prefix = request.uri.queryParameters["origin_prefix"].map(String.init),
                    !prefix.isEmpty, prefix.count <= 120
                else { throw WorldAPIError.invalidQuery(name: "origin_prefix") }
                guard let raw = request.uri.queryParameters["since"],
                    let since = WorldJSON.date(from: String(raw))
                else { throw WorldAPIError.invalidQuery(name: "since") }
                let limit = try pageLimit(request)
                let room = try roomOnly(request)
                return try await execute {
                    var page = try await service.overwrittenFacts(
                        originPrefix: prefix, since: since, limit: limit)
                    if room {
                        page.items = page.items.filter {
                            $0.replaced.isHeard(by: nil) && $0.by.isHeard(by: nil)
                        }
                    }
                    return try jsonResponse(page)
                }
            }
        }

        // What the world's predicates mean: the glossary its minds read. A Wizard may reword.
        router.get("v1/fact-kinds") { _, _ in
            await respond {
                try await execute { try jsonResponse(await service.factKinds()) }
            }
        }

        router.put("v1/fact-kinds/:predicate") { request, context in
            await respond {
                try requireJSON(request)
                guard let raw = context.parameters.get("predicate"),
                    let predicate = raw.removingPercentEncoding, !predicate.isEmpty,
                    predicate.count <= 120
                else { throw WorldAPIError.invalidQuery(name: "predicate") }
                let update = try await decode(
                    FactKindUpdate.self, from: request, maximumBytes: limits.maximumBodyBytes)
                guard !update.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    update.meaning.count <= 500
                else { throw WorldAPIError.invalidQuery(name: "meaning") }
                return try await execute {
                    try jsonResponse(await service.setFactKind(predicate, update))
                }
            }
        }

        // One local day, for the nightly memory job: happenings, the conversation, the scenes'
        // lines, and what was cast. `mind=character:kenny` is that bird's own record, with no
        // other bird's whispers (#261) or what was learned in them (#263); `room=true` is the
        // room's alone, for the librarian; with neither the record is whole.
        router.get("v1/days/:day") { request, context in
            await respond {
                let day = try dayParameter(context)
                let mind = try request.uri.queryParameters["mind"].map {
                    try EntityID(validating: String($0))
                }
                let room = try roomOnly(request)
                return try await execute {
                    guard let digest = try await service.dayDigest(day) else {
                        return try jsonResponse(
                            WorldAPIErrorResponse(error: "not_found", message: "No such day"),
                            status: .notFound)
                    }
                    if room { return try jsonResponse(digest.heard(by: nil)) }
                    return try jsonResponse(mind.map { digest.heard(by: $0) } ?? digest)
                }
            }
        }

        // One entity, whole: the Viewer's entity page.
        router.get("v1/entities/:id") { _, context in
            await respond {
                guard let raw = context.parameters.get("id"),
                    let entityID = raw.removingPercentEncoding.flatMap(EntityID.init(rawValue:))
                else { throw WorldAPIError.invalidQuery(name: "id") }
                return try await execute { try jsonResponse(await service.entity(entityID)) }
            }
        }

        // Search: anything by a word, over MongoDB's text index - entities best first, each
        // with the facts that matched.
        router.get("v1/search") { request, _ in
            await respond {
                guard
                    let query = request.uri.queryParameters["q"].map(String.init)?
                        .removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !query.isEmpty
                else { throw WorldAPIError.invalidQuery(name: "q") }
                let limit = min(
                    max(
                        request.uri.queryParameters["limit"].flatMap { Int($0) }
                            ?? WorldSearchLimits.defaultHits, 1),
                    WorldSearchLimits.maximumHits)
                return try await execute {
                    try jsonResponse(await service.search(query, limit: limit))
                }
            }
        }

        // Why?: the fact, the events and facts it was derived from, and what superseded it.
        router.get("v1/facts/:factID/explain") { _, context in
            await respond {
                guard let raw = context.parameters.get("factID"),
                    let factID = raw.removingPercentEncoding.flatMap(FactID.init(rawValue:))
                else { throw WorldAPIError.invalidQuery(name: "fact_id") }
                return try await execute {
                    guard let explanation = try await service.explain(factID: factID) else {
                        return Response(status: .notFound)
                    }
                    return try jsonResponse(explanation)
                }
            }
        }

        // Remember a day by hand: the world records the same `memory.consolidate` event the
        // nightly clock would, and the mind with a memory model does the rest.
        router.post("v1/days/:day/remember") { _, context in
            await respond {
                let day = try dayParameter(context)
                return try await execute {
                    try jsonResponse(
                        WorldEventAcceptanceResponse(try await service.remember(day)),
                        status: .accepted)
                }
            }
        }

        router.get("v1/timers") { request, _ in
            await respond {
                let status = try request.uri.queryParameters["status"].map {
                    guard let status = WorldTimerStatus(rawValue: String($0)) else {
                        throw WorldAPIError.invalidQuery(name: "status")
                    }
                    return status
                }
                let after = try request.uri.queryParameters["after_timer_id"].map {
                    try TimerID(validating: String($0))
                }
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(
                        await service.timers(status: status, after: after, limit: limit)
                    )
                }
            }
        }

        router.get("v1/snapshot") { request, _ in
            await respond {
                let limit = try pageLimit(request)
                return try await execute {
                    try jsonResponse(await service.snapshot(limit: limit))
                }
            }
        }

        router.get("v1/stream") { request, _ in
            await respond {
                try validateOrigin(request)
                let querySequence = try request.uri.queryParameters["after_sequence"].map {
                    guard let value = Int64($0), value >= 0 else {
                        throw WorldAPIError.invalidQuery(name: "after_sequence")
                    }
                    return value
                }
                let lastEventSequence = try header("last-event-id", from: request).map {
                    guard let value = Int64($0), value >= 0 else {
                        throw WorldAPIError.invalidQuery(name: "Last-Event-ID")
                    }
                    return value
                }
                let afterSequence = querySequence ?? lastEventSequence
                let service = self.service
                let stream = try await execute { try await service.subscribe() }
                let maximumPageSize = limits.maximumPageSize
                return Response(
                    status: .ok,
                    headers: [
                        .contentType: "text/event-stream; charset=utf-8",
                        .cacheControl: "no-cache",
                    ],
                    body: ResponseBody { writer in
                        await withGracefulShutdownHandler {
                            await writeEventStream(
                                afterSequence: afterSequence,
                                stream: stream,
                                maximumPageSize: maximumPageSize,
                                service: service,
                                writer: &writer
                            )
                        } onGracefulShutdown: {
                            Task {
                                await service.finishSubscriptions()
                            }
                        }
                    }
                )
            }
        }
    }

    /// WorldMCP: the Model Context Protocol over stateless Streamable HTTP at one endpoint,
    /// `/world/mcp`. POST carries one JSON-RPC message and answers with JSON (never the legacy
    /// `/sse` + `/message` pair); GET and DELETE are 405, since the world sends nothing
    /// unasked and keeps no sessions. Read only, through the same services as the rest.
    func addMCPRoutes(to router: RouterGroup<BasicRequestContext>, version: String) {
        let mcp = WorldMCP(
            service: service, conversationService: conversationService,
            sceneService: sceneService, version: version,
            houseConversation: configuration.houseConversation)
        router.post("mcp") { request, _ in
            await respond {
                try validateOrigin(request)
                try requireJSON(request)
                let body = try await request.body.collect(upTo: limits.maximumBodyBytes)
                return try await execute {
                    guard let answer = await mcp.handle(Data(buffer: body)) else {
                        return Response(status: .accepted)
                    }
                    return Response(
                        status: .ok,
                        headers: [.contentType: "application/json; charset=utf-8"],
                        body: ResponseBody(byteBuffer: ByteBuffer(bytes: answer)))
                }
            }
        }
        router.get("mcp") { _, _ in
            Response(status: .methodNotAllowed, headers: [.allow: "POST"])
        }
        router.delete("mcp") { _, _ in
            Response(status: .methodNotAllowed, headers: [.allow: "POST"])
        }
    }

    private func validateOrigin(_ request: Request) throws {
        guard let origin = request.headers[.origin] else { return }
        guard configuration.allowedOrigins.contains(String(origin)) else {
            throw WorldAPIError.invalidOrigin
        }
    }

    private func requireJSON(_ request: Request) throws {
        guard let contentType = request.headers[.contentType],
            contentType.split(separator: ";", maxSplits: 1)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == "application/json"
        else {
            throw WorldAPIError.unsupportedMediaType
        }
    }

    /// The `:day` of a `/v1/days/...` route: a real calendar day, `YYYY-MM-DD`.
    private func dayParameter(_ context: BasicRequestContext) throws -> String {
        guard let day = context.parameters.get("day"),
            MemoryConfiguration.bounds(ofDay: day, in: .current) != nil
        else { throw WorldAPIError.invalidQuery(name: "day") }
        return day
    }

    /// `room=true`: only what the room heard - no fact learned in a whisper (#263). The
    /// librarian reads so: it is Beaky, its questions are asked in the room, and what it files
    /// is the world's.
    private func roomOnly(_ request: Request) throws -> Bool {
        guard let raw = request.uri.queryParameters["room"] else { return false }
        guard raw == "true" || raw == "false" else {
            throw WorldAPIError.invalidQuery(name: "room")
        }
        return raw == "true"
    }

    private func pageLimit(_ request: Request) throws -> Int {
        guard let rawLimit = request.uri.queryParameters["limit"] else {
            return limits.defaultPageSize
        }
        guard let limit = Int(rawLimit), (1...limits.maximumPageSize).contains(limit) else {
            throw WorldAPIError.invalidQuery(name: "limit")
        }
        return limit
    }

    private func nonnegativeInt64Query(
        _ name: String,
        request: Request,
        default defaultValue: Int64
    ) throws -> Int64 {
        guard let rawValue = request.uri.queryParameters[Substring(name)] else {
            return defaultValue
        }
        guard let value = Int64(rawValue), value >= 0 else {
            throw WorldAPIError.invalidQuery(name: name)
        }
        return value
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type,
        from request: Request,
        maximumBytes: Int
    ) async throws -> Value {
        let buffer = try await request.body.collect(upTo: maximumBytes)
        return try WorldJSON.makeDecoder().decode(type, from: buffer)
    }

    private func applyTraceHeaders(
        from request: Request,
        to event: inout WorldEventEnvelope
    ) throws {
        guard event.trace == nil else { return }
        event.trace = try traceContext(from: request)
    }

    private func traceContext(from request: Request) throws -> W3CTraceContext? {
        guard let traceparent = header("traceparent", from: request) else { return nil }
        return try W3CTraceContext(
            traceparent: traceparent,
            tracestate: header("tracestate", from: request),
            baggage: header("baggage", from: request)
        )
    }

    private func sceneID(from context: BasicRequestContext) throws -> SceneID {
        guard let raw = context.parameters.get("sceneID") else {
            throw WorldAPIError.invalidQuery(name: "scene_id")
        }
        return try SceneID(validating: raw)
    }

    private func filingID(from context: BasicRequestContext) throws -> EventID {
        guard let raw = context.parameters.get("filingID"),
            let id = raw.removingPercentEncoding.flatMap(EventID.init(rawValue:))
        else { throw WorldAPIError.invalidQuery(name: "filing_id") }
        return id
    }

    private func characterID(from context: BasicRequestContext) throws -> EntityID {
        guard let raw = context.parameters.get("characterID") else {
            throw WorldAPIError.invalidQuery(name: "character_id")
        }
        return try EntityID(validating: raw)
    }

    private func header(_ name: String, from request: Request) -> String? {
        request.headers.first { $0.name.canonicalName == name }?.value
    }

    private func respond(
        onError: (any Error) -> Void = { _ in },
        _ operation: () async throws -> Response
    ) async -> Response {
        do {
            return try await operation()
        } catch {
            onError(error)
            return (try? errorResponse(for: error))
                ?? Response(status: .internalServerError)
        }
    }

    /// One request's work, under the concurrency limit and the time limit. The time limit
    /// stops the *waiting* - past it the caller is told 504 - not the work, which runs to its
    /// end and keeps its permit until then. Cancelling it tore world state mid-write: a scene
    /// saved with Beaky's floor, its offer never sent and its deadline never set, open for good
    /// (#226). A client that hangs up does not cancel it either.
    private func execute<Value: Sendable>(
        _ operation: @Sendable @escaping () async throws -> Value
    ) async throws -> Value {
        let limiter = concurrencyLimiter
        let work = Task { try await limiter.withPermit { try await operation() } }
        return try await Self.awaiting(work, atMost: limits.maximumRequestDuration)
    }

    /// The work's outcome, or `requestTimedOut` once `limit` has passed - whichever is first.
    /// The work is never cancelled.
    static func awaiting<Value: Sendable>(
        _ work: Task<Value, any Error>, atMost limit: Duration
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let first = FirstOutcome(continuation)
            let clock = Task {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                await first.settle(.failure(WorldAPIError.requestTimedOut))
            }
            Task {
                let result = await work.result
                clock.cancel()
                await first.settle(result)
            }
        }
    }

    private func errorResponse(for error: any Error) throws -> Response {
        let status: HTTPResponse.Status
        let code: String
        switch error {
        case WorldAPIError.invalidOrigin:
            status = .forbidden
            code = "origin_not_allowed"
        case WorldAPIError.unsupportedMediaType:
            status = .unsupportedMediaType
            code = "unsupported_media_type"
        case WorldAPIError.invalidQuery:
            status = .badRequest
            code = "invalid_query"
        case WorldAPIError.conversationIdentityMismatch:
            status = .conflict
            code = "conversation_identity_mismatch"
        case WorldAPIError.batchTooLarge:
            status = .contentTooLarge
            code = "batch_too_large"
        case WorldAPIError.overloaded, WorldProcessingError.queueFull,
            WorldSubscriptionError.subscriptionLimitReached:
            status = .serviceUnavailable
            code = "overloaded"
        case WorldAPIError.requestTimedOut:
            status = .gatewayTimeout
            code = "request_timeout"
        case WorldAPIError.databaseUnavailable,
            MongoWorldPersistenceProviderError.unavailable:
            status = .serviceUnavailable
            code = "persistence_unavailable"
        case let responseError as any HTTPResponseError
        where responseError.status == .contentTooLarge:
            status = .contentTooLarge
            code = "body_too_large"
        case WorldContractError.characterSessionNotLive:
            status = .conflict
            code = "logged_in_elsewhere"
        case is DecodingError, is WorldContractError, is WorldIdentifierError:
            status = .badRequest
            code = "invalid_request"
        default:
            status = .internalServerError
            code = "internal_error"
            // The client gets a plain 500; the operator gets the reason.
            logger.error(
                "A request failed inside Creature World", metadata: ["error": "\(error)"])
        }
        let message =
            status == .internalServerError
            ? "Creature World could not complete the request"
            : error.localizedDescription
        return try jsonResponse(
            WorldAPIErrorResponse(error: code, message: message),
            status: status
        )
    }

    private func jsonResponse<Value: Encodable>(
        _ value: Value,
        status: HTTPResponse.Status = .ok
    ) throws -> Response {
        let data = try WorldJSON.makeEncoder().encode(value)
        return Response(
            status: status,
            headers: [.contentType: "application/json; charset=utf-8"],
            body: ResponseBody(byteBuffer: ByteBuffer(bytes: data))
        )
    }

    private func writeSSE<Value: Encodable>(
        event: String,
        id: String?,
        value: Value,
        writer: inout any ResponseBodyWriter
    ) async throws {
        let data = try WorldJSON.makeEncoder().encode(value)
        var message = "event: \(event)\n"
        if let id {
            message += "id: \(id)\n"
        }
        message += "data: \(String(decoding: data, as: UTF8.self))\n\n"
        try await writer.write(ByteBuffer(string: message))
    }

    private func writeEventStream(
        afterSequence: Int64?,
        stream: WorldDeltaStream,
        maximumPageSize: Int,
        service: any WorldApplicationService,
        writer: inout any ResponseBodyWriter
    ) async {
        var lastSequence = afterSequence ?? 0
        do {
            if afterSequence == nil {
                let snapshot = try await execute {
                    try await service.snapshot(limit: maximumPageSize)
                }
                try await writeSSE(
                    event: "snapshot",
                    id: String(snapshot.latestSequence),
                    value: snapshot,
                    writer: &writer
                )
                lastSequence = snapshot.latestSequence
            } else {
                var hasMore = true
                while hasMore {
                    let querySequence = lastSequence
                    let page = try await execute {
                        try await service.events(after: querySequence, limit: maximumPageSize)
                    }
                    for event in page.events {
                        try await writeSSE(
                            event: "event",
                            id: event.worldSequence.map(String.init),
                            value: event,
                            writer: &writer
                        )
                    }
                    lastSequence = page.nextSequence
                    hasMore = page.hasMore
                }
            }

            for try await delta in stream {
                guard let sequence = delta.event.worldSequence, sequence > lastSequence else {
                    continue
                }
                try await writeSSE(
                    event: "delta",
                    id: String(sequence),
                    value: delta,
                    writer: &writer
                )
                lastSequence = sequence
            }
        } catch {
            try? await writeSSE(
                event: "resnapshot_required",
                id: nil,
                value: WorldAPIErrorResponse(
                    error: "stream_unavailable",
                    message: "Reconnect without after_sequence to fetch a new snapshot"
                ),
                writer: &writer
            )
        }
        try? await writer.finish(nil)
    }

    private func writeConversationStream(
        conversationID: ConversationID,
        stream: ConversationItemStream,
        writer: inout any ResponseBodyWriter
    ) async {
        do {
            try await writeSSE(
                event: "ready",
                id: nil,
                value: ConversationStreamReady(conversationID: conversationID),
                writer: &writer
            )
            for await update in stream {
                switch update {
                case .item(let item):
                    try await writeSSE(
                        event: "item",
                        id: item.itemID.rawValue,
                        value: item,
                        writer: &writer
                    )
                case .heartbeat:
                    try await writer.write(ByteBuffer(string: ": keep-alive\n\n"))
                }
            }
        } catch {
            // The stream's termination removes its broker subscription.
        }
        try? await writer.finish(nil)
    }

}

private struct ConversationStreamReady: Encodable {
    let conversationID: ConversationID

    private enum CodingKeys: String, CodingKey {
        case conversationID = "conversation_id"
    }
}

/// Whichever of a request's work and its time limit settles first answers the caller; the
/// other is ignored.
private actor FirstOutcome<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func settle(_ result: Result<Value, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

extension WorldFactPage {
    /// With `roomOnly`, the page less every fact learned in a whisper (#263); the cursor stays
    /// the page's own, so a reader pages on as before.
    fileprivate func heard(roomOnly: Bool) -> WorldFactPage {
        guard roomOnly else { return self }
        var heard = self
        heard.facts = facts.filter { $0.isHeard(by: nil) }
        return heard
    }
}
