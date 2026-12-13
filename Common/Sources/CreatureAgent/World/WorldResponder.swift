import AsyncHTTPClient
import Foundation
import Logging
import Metrics
import NIOCore
import Observability
import Tracing
import WorldCore

/// What the world did with a turn Beaky wanted to say.
enum WorldResponseOutcome: Equatable, Sendable {
    /// The world carried the turn; delivery was decided and recorded.
    case accepted(CharacterDeliveryOutcome)
    /// The world had already carried a turn with this response identity.
    case duplicate(CharacterDeliveryOutcome)
    /// The world refused the turn for good; retrying the same intent would not help.
    case rejected(code: String, message: String)
}

enum WorldResponderError: Error, Equatable {
    case unavailable(status: UInt)
    /// The world refused for good (4xx); retrying the same request would not help.
    case rejected(code: String, message: String)
}

/// Something that can ask the world where a turn should be performed, before the words exist.
protocol WorldStaging: Sendable {
    func stage(
        _ request: CharacterStageRequest,
        in conversationID: ConversationID
    ) async throws -> CharacterStageResult
}

/// Something that can carry Beaky's turn to the world — routed by the world, or performed by
/// the mind on a stage the world decided.
protocol WorldTurnResponding: WorldStaging {
    func submit(_ intent: CharacterUtteranceIntent) async throws -> WorldResponseOutcome
    func record(_ performance: CharacterPerformance) async throws -> WorldResponseOutcome
    /// Answers the floor in a scene; the world says whether it was still this character's turn.
    func submit(_ turn: SceneTurnSubmission, to sceneID: SceneID) async throws -> SceneTurnResult
    /// Tells the world something April said: a `facts.given` cast with her as the source.
    func cast(_ event: WorldEventEnvelope) async throws
}

/// Carries a `CharacterUtteranceIntent` to Creature World and reads back what happened.
///
/// A 5xx or transport failure throws so the caller can retry from the cursor; a 4xx is a
/// rejection the caller must record and move past — most importantly the identity conflict a
/// replayed consideration produces when the model phrased its answer differently the second time.
struct WorldResponder: WorldTurnResponding {
    private let client: HTTPClient
    private let quietClient: HTTPClient
    private let worldURL: URL
    private let logger: Logger
    private let heartbeatDuration = Metrics.Timer(label: "creature_agent.world.heartbeat_duration")
    private let heartbeats = Counter(label: "creature_agent.world.heartbeats")
    private let heartbeatFailures = Counter(label: "creature_agent.world.heartbeat_failures")
    private let outcomeCounter = Counter(label: "creature_agent.world.responses")

    init(client: HTTPClient, quietClient: HTTPClient, worldURL: URL, logger: Logger) {
        self.quietClient = quietClient
        self.client = client
        self.worldURL = worldURL
        self.logger = logger
    }

    func stage(
        _ stageRequest: CharacterStageRequest,
        in conversationID: ConversationID
    ) async throws -> CharacterStageResult {
        try await withSpan("creature.world.stage", ofKind: .client) { span in
            span.attributes["conversation.id"] = conversationID.rawValue
            span.attributes["conversation.response.id"] = stageRequest.responseID.rawValue
            let (status, body) = try await post(
                stageRequest, to: conversationID, route: "stage", span: span)
            guard status == 200 else {
                throw Self.failure(status: status, body: body)
            }
            let result = try WorldJSON.makeDecoder().decode(CharacterStageResult.self, from: body)
            span.attributes["conversation.stage.disposition"] = result.disposition.rawValue
            span.attributes["conversation.delivery.route"] = result.decision.route.rawValue
            span.attributes["conversation.delivery.reason"] = result.decision.reason.rawValue
            return result
        }
    }

    func submit(_ intent: CharacterUtteranceIntent) async throws -> WorldResponseOutcome {
        try await withSpan("creature.world.respond", ofKind: .client) { span in
            span.attributes["conversation.id"] = intent.conversationID.rawValue
            span.attributes["conversation.response.id"] = intent.responseID.rawValue
            let (status, body) = try await post(
                intent, to: intent.conversationID, route: "responses", span: span)
            return try outcome(status: status, body: body, span: span)
        }
    }

    func record(_ performance: CharacterPerformance) async throws -> WorldResponseOutcome {
        try await withSpan("creature.world.perform", ofKind: .client) { span in
            let intent = performance.intent
            span.attributes["conversation.id"] = intent.conversationID.rawValue
            span.attributes["conversation.response.id"] = intent.responseID.rawValue
            span.attributes["conversation.delivery.attempt.id"] = performance.attemptID.rawValue
            span.attributes["conversation.delivery.state"] = performance.outcome.state.rawValue
            let (status, body) = try await post(
                performance, to: intent.conversationID, route: "performances", span: span)
            return try outcome(status: status, body: body, span: span)
        }
    }

    func submit(_ turn: SceneTurnSubmission, to sceneID: SceneID) async throws -> SceneTurnResult {
        try await withSpan("creature.world.scene_turn", ofKind: .client) { span in
            span.attributes["scene.id"] = sceneID.rawValue
            span.attributes["conversation.response.id"] = turn.responseID.rawValue
            span.attributes["scene.turn.pass"] = turn.text == nil
            let (status, body) = try await post(
                turn, path: ["scenes", sceneID.rawValue, "turns"], span: span)
            // 409 carries the scene with the floor elsewhere; it is an answer, not an error.
            guard status == 202 || status == 200 || status == 409 else {
                throw Self.failure(status: status, body: body)
            }
            let result = try WorldJSON.makeDecoder().decode(SceneTurnResult.self, from: body)
            span.attributes["scene.turn.disposition"] = result.disposition.rawValue
            return result
        }
    }

    func cast(_ event: WorldEventEnvelope) async throws {
        try await withSpan("creature.world.cast", ofKind: .client) { span in
            span.attributes["world.event_type"] = event.type.rawValue
            let (status, body) = try await post(event, path: ["events"], span: span)
            // 200 is a duplicate the world already has; that is fine.
            guard status == 202 || status == 200 else {
                throw Self.failure(status: status, body: body)
            }
        }
    }

    private func post<Body: Encodable>(
        _ payload: Body,
        to conversationID: ConversationID,
        route: String,
        span: any Span
    ) async throws -> (status: UInt, body: Data) {
        try await post(
            payload,
            path: ["conversations", conversationID.rawValue, route],
            span: span
        )
    }

    private func post<Body: Encodable>(
        _ payload: Body,
        path: [String],
        span: any Span
    ) async throws -> (status: UInt, body: Data) {
        let response = try await sendPost(payload, path: path)
        span.attributes["http.response.status_code"] = Int(response.status.code)
        return (UInt(response.status.code), try await responseData(response))
    }

    private func sendPost<Body: Encodable>(
        _ payload: Body, path: [String], heartbeat: HeartbeatTrace? = nil
    ) async throws -> HTTPClientResponse {
        var url = worldURL
        for component in path {
            url.append(path: component)
        }
        var request = HTTPClientRequest(url: url.absoluteString)
        request.method = .POST
        request.headers.add(name: "content-type", value: "application/json")
        request.body = .bytes(try WorldJSON.makeEncoder().encode(payload))
        if let heartbeat {
            request.headers.add(name: HeartbeatTrace.header, value: heartbeat.id.uuidString)
        }
        // AsyncHTTPClient creates a POST span even without a surrounding manual span.
        let transport = heartbeat?.sampled == false ? quietClient : client
        return try await transport.execute(request, timeout: .seconds(15), logger: logger)
    }

    private func responseData(_ response: HTTPClientResponse) async throws -> Data {
        // NIOCore's readableBytesView works on Linux, where ByteBuffer has no Data bridge.
        Data(try await response.body.collect(upTo: 1_048_576).readableBytesView)
    }

    private func outcome(status: UInt, body: Data, span: any Span) throws -> WorldResponseOutcome {
        switch status {
        case 202, 200:
            let result = try WorldJSON.makeDecoder().decode(
                CharacterDeliveryResult.self, from: body)
            span.attributes["conversation.delivery.route"] = result.outcome.route.rawValue
            span.attributes["conversation.delivery.disposition"] = result.disposition.rawValue
            Counter(
                label: "creature_agent.world.responses",
                dimensions: [("disposition", result.disposition.rawValue)]
            ).increment()
            return result.disposition == .accepted
                ? .accepted(result.outcome)
                : .duplicate(result.outcome)
        case 400..<500:
            let error =
                (try? WorldJSON.makeDecoder().decode(WorldErrorBody.self, from: body))
                ?? WorldErrorBody(error: "rejected", message: "HTTP \(status)")
            span.attributes["conversation.delivery.disposition"] = "rejected"
            span.attributes["error.type"] = error.error
            Counter(
                label: "creature_agent.world.responses",
                dimensions: [("disposition", "rejected")]
            ).increment()
            return .rejected(code: error.error, message: error.message)
        default:
            throw WorldResponderError.unavailable(status: status)
        }
    }

    /// A 4xx becomes a rejection the caller can reason about; anything else is the world away.
    private static func failure(status: UInt, body: Data) -> WorldResponderError {
        guard (400..<500).contains(status) else {
            return .unavailable(status: status)
        }
        let error =
            (try? WorldJSON.makeDecoder().decode(WorldErrorBody.self, from: body))
            ?? WorldErrorBody(error: "rejected", message: "HTTP \(status)")
        return .rejected(code: error.error, message: error.message)
    }
}

extension WorldResponder: WorldSessionClient {
    func login(_ characterID: EntityID, _ loginRequest: CharacterLoginRequest) async throws
        -> CharacterLoginResult
    {
        try await withSpan("creature.world.login", ofKind: .client) { span in
            let (status, body) = try await post(
                loginRequest, path: ["characters", characterID.rawValue, "login"], span: span)
            // 409 carries the session that holds the character; it is an answer, not an error.
            guard status == 200 || status == 409 else {
                throw Self.failure(status: status, body: body)
            }
            return try WorldJSON.makeDecoder().decode(CharacterLoginResult.self, from: body)
        }
    }

    func heartbeat(_ characterID: EntityID, _ reference: CharacterSessionReference) async throws
        -> CharacterSession
    {
        try await renew(characterID, reference, trace: HeartbeatTrace())
    }

    func renew(
        _ characterID: EntityID, _ reference: CharacterSessionReference,
        trace: HeartbeatTrace
    ) async throws -> CharacterSession {
        let started = ContinuousClock.now
        heartbeats.increment()
        let name = "creature.world.heartbeat"
        let span = trace.sampled ? startSpan(name, context: .topLevel, ofKind: .client) : nil
        var code: Int?
        var failure: (any Error)?
        defer {
            heartbeatDuration.record(duration: ContinuousClock.now - started)
            trace.finish(
                name: name, kind: .client, character: characterID.rawValue,
                status: code, error: failure, existing: span)
        }
        do {
            let response = try await ServiceContext.$current.withValue(span?.context) {
                try await sendPost(
                    reference, path: ["characters", characterID.rawValue, "heartbeat"],
                    heartbeat: trace)
            }
            let status = UInt(response.status.code)
            code = Int(status)
            let body = try await responseData(response)
            guard status == 200 else { throw Self.failure(status: status, body: body) }
            return try WorldJSON.makeDecoder().decode(CharacterSession.self, from: body)
        } catch {
            heartbeatFailures.increment()
            failure = error
            throw error
        }
    }

    func logout(_ characterID: EntityID, _ reference: CharacterSessionReference) async throws
        -> CharacterSession
    {
        let (status, body) = try await withSpan("creature.world.logout", ofKind: .client) {
            span in
            try await post(
                reference, path: ["characters", characterID.rawValue, "logout"], span: span)
        }
        guard status == 200 else { throw Self.failure(status: status, body: body) }
        return try WorldJSON.makeDecoder().decode(CharacterSession.self, from: body)
    }
}

private struct WorldErrorBody: Decodable {
    let error: String
    let message: String
}
