import AsyncHTTPClient
import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import Observability
import ServiceContextModule
import TestTracing
import Testing
import WorldCore

@testable import creature_agent

@Suite("Beaky's mind in the world", .serialized)
struct WorldMindServiceTests {
    private let logger = Logger(label: "world-mind-tests")
    private let beaky = try! EntityID(validating: "character:beaky")
    private let april = try! EntityID(validating: "person:april")

    @Test("Renewal failures are traced even outside the sample, including a malformed 200")
    func heartbeatFailures() async throws {
        _ = testTracer
        let router = Router(context: BasicRequestContext.self)
        router.post("world/v1/characters/:characterID/heartbeat") { request, context in
            let character = context.parameters.get("characterID")
            if character == "character:healthy" {
                let now = Date()
                let session = try CharacterSession(
                    characterID: EntityID(validating: "character:healthy"),
                    regionID: EntityID(validating: "region:home"),
                    instance: CharacterMindInstance(host: "test", processID: 1),
                    loggedInAt: now, lastHeartbeatAt: now, expiresAt: now.addingTimeInterval(30))
                let data = try WorldJSON.makeEncoder().encode(session)
                return Response(status: .ok, body: .init(byteBuffer: ByteBuffer(bytes: data)))
            }
            if character == "character:large" {
                return Response(
                    status: .ok, body: .init(byteBuffer: ByteBuffer(repeating: 0, count: 1_048_577))
                )
            }
            if character == "character:rejected" {
                return Response(
                    status: .conflict,
                    body: .init(
                        byteBuffer: ByteBuffer(
                            string: #"{"error":"refused","message":"private-canary"}"#)))
            }
            let status: HTTPResponse.Status =
                switch context.parameters.get("characterID") {
                case "character:unavailable": .serviceUnavailable
                default: .ok
                }
            return Response(status: status, body: .init(byteBuffer: ByteBuffer(string: "{}")))
        }
        let app = Application(
            router: router, configuration: .init(address: .hostname("127.0.0.1", port: 0)))
        try await app.test(.live) { live in
            let port = try #require(live.port)
            var config = HTTPClient.Configuration()
            config.tracing.tracer = nil
            let quiet = HTTPClient(eventLoopGroupProvider: .singleton, configuration: config)
            let responder = WorldResponder(
                client: .shared, quietClient: quiet,
                worldURL: URL(string: "http://127.0.0.1:\(port)/world/v1")!, logger: logger)
            let reference = CharacterSessionReference(sessionID: .generated())
            do {
                for prefix in ["00000001", "00000064"] {
                    let id = try #require(UUID(uuidString: prefix + UUID().uuidString.dropFirst(8)))
                    let character = try EntityID(validating: "character:healthy")
                    let session = try await responder.renew(
                        character, reference, trace: HeartbeatTrace(id: id))
                    #expect(session.characterID == character)
                    let matching = testTracer.finishedSpans.filter {
                        $0.attributes.get("http.request.id") == .string(id.uuidString)
                    }
                    #expect(matching.count == (prefix == "00000064" ? 1 : 0))
                }
                for (character, status) in [
                    ("rejected", 409), ("unavailable", 503), ("malformed", 200), ("large", 200),
                ] {
                    let id = try #require(
                        UUID(uuidString: "00000001" + UUID().uuidString.dropFirst(8)))
                    let trace = HeartbeatTrace(id: id)
                    #expect(!trace.sampled)
                    let entity = try EntityID(validating: "character:\(character)")
                    await #expect(throws: (any Error).self) {
                        try await responder.renew(entity, reference, trace: trace)
                    }
                    let spans = testTracer.finishedSpans.filter {
                        $0.attributes.get("http.request.id") == .string(id.uuidString)
                    }
                    #expect(spans.count == 1)
                    let span = try #require(spans.first)
                    #expect(span.operationName == "creature.world.heartbeat")
                    #expect(span.status?.code == .error)
                    #expect(span.errors.count == 1)
                    if status == 409 {
                        #expect(
                            span.errors.first?.attributes.get("exception.message")
                                == .string("WorldResponderError"))
                    }
                    #expect(
                        span.attributes.get("http.response.status_code") == .int64(Int64(status)))
                }
            } catch {
                try? await quiet.shutdown()
                throw error
            }
            try await quiet.shutdown()
        }
    }

    @Test("The cursor is durable, monotonic, and bound to one world")
    func cursorSurvivesRestartAndIgnoresOtherWorlds() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("world-cursor-\(UUID().uuidString)")
        let worldURL = URL(string: "http://world.test:8001/world/v1")!

        let cursor = WorldAgentCursor(stateDirectory: directory, worldURL: worldURL, logger: logger)
        #expect(await cursor.current() == nil)
        try await cursor.advance(to: 41)
        try await cursor.advance(to: 40)
        #expect(await cursor.current() == 41)

        let restarted = WorldAgentCursor(
            stateDirectory: directory, worldURL: worldURL, logger: logger)
        #expect(await restarted.current() == 41)

        let otherWorld = WorldAgentCursor(
            stateDirectory: directory,
            worldURL: URL(string: "http://fuzzball:8001/world/v1")!,
            logger: logger
        )
        #expect(await otherWorld.current() == nil)
    }

    @Test("A fresh mind starts from the present, answers April, and moves its cursor")
    func answersAprilFromTheSnapshot() async throws {
        let stub = StubWorld()
        let percept = try makePercept(text: "Beaky, are you awake?")
        await stub.script(connection: 0) { lastEventID in
            #expect(lastEventID == nil)
            return [
                .snapshot(latestSequence: 10),
                .delta(sequence: 11, envelope: try self.envelope(for: percept)),
                .delta(sequence: 12, envelope: try self.envelope(type: "test.unrelated")),
            ]
        }
        await stub.script(connection: 1) { lastEventID in
            #expect(lastEventID == 12)
            return []
        }
        try await Harness.run(
            stub: stub,
            logger: logger,
            respond: { transcript, _ in
                #expect(transcript.last?.content == "Beaky, are you awake?")
                return "Wide awake, April!"
            }
        ) { harness in
            try await harness.runUntil {
                let responded = await stub.responses.count == 1
                let advanced = await harness.cursorAt() == 12
                return responded && advanced
            }
        }

        let posted = try #require(await stub.responses.first)
        #expect(posted.text == "Wide awake, April!")
        #expect(posted.inResponseToUtteranceID == percept.utterance.utteranceID)
        #expect(posted.responseID == CharacterMind.responseID(for: percept.considerationID))
    }

    @Test("A house tag asks the house as April's request, never spoken, only when the mind decides")
    func asksTheHouse() async throws {
        for (mode, asks) in [(HouseAskMode.mind, true), (.words, false)] {
            let stub = StubWorld()
            let percept = try makePercept(text: "Beaky, movie time please")
            await stub.script(connection: 0) { _ in
                [
                    .snapshot(latestSequence: 10),
                    .delta(sequence: 11, envelope: try self.envelope(for: percept)),
                ]
            }
            await stub.script(connection: 1) { _ in [] }
            try await Harness.run(
                stub: stub, logger: logger,
                houseAsks: HouseAsks(askedBy: mode, scenes: ["Movie Time", "Goodnight"]),
                respond: { _, _ in "[house: Movie Time] Popcorn mode, April!" }
            ) { harness in
                try await harness.runUntil {
                    let responded = await stub.responses.count == 1
                    let cast = await stub.casts.count == (asks ? 1 : 0)
                    return responded && cast
                }
            }
            let posted = try #require(await stub.responses.first)
            #expect(posted.text == "Popcorn mode, April!")
            let casts = await stub.casts
            guard asks else {
                #expect(casts.isEmpty)
                continue
            }
            #expect(casts.map(\.type) == [HouseEvents.sceneRequested])
            #expect(casts[0].source.id.rawValue == "mind:beaky")
            #expect(casts[0].source.kind == "mind")
            #expect(casts[0].payload["scene"] == .string("Movie Time"))
            #expect(casts[0].payload["requested_by"] == .string("person:april"))
            #expect(
                casts[0].payload["utterance_id"] == .string(percept.utterance.utteranceID.rawValue))
        }
    }

    @Test("What April tells her is cast into the world, and the tag is never in her words")
    func learnsWhatAprilSays() async throws {
        let stub = StubWorld()
        let percept = try makePercept(
            text:
                "Jesse's coming Tuesday afternoon to finish the deck, and Polly lives in Portland now."
        )
        await stub.script(connection: 0) { _ in
            [
                .snapshot(latestSequence: 10),
                .delta(sequence: 11, envelope: try self.envelope(for: percept)),
            ]
        }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(
            stub: stub,
            logger: logger,
            respond: { _, _ in
                """
                Tuesday it is; I will keep an eye on the driveway for him.
                [learned: person: Jesse | visitor.expected | Tuesday afternoon, to finish the deck | tomorrow]
                [learned: person: Polly | person.description | April's sister, lives in Portland | never]
                """
            }
        ) { harness in
            try await harness.runUntil {
                let responded = await stub.responses.count == 1
                let cast = await stub.casts.count == 2
                return responded && cast
            }
        }

        let posted = try #require(await stub.responses.first)
        #expect(posted.text == "Tuesday it is; I will keep an eye on the driveway for him.")
        let casts = await stub.casts
        #expect(casts.map(\.type.rawValue) == ["facts.given", "facts.given"])
        #expect(casts[0].payload["subject_id"] == .string("person:jesse"))
        #expect(casts[0].payload["predicate"] == .string("visitor.expected"))
        #expect(casts[0].payload["value"] == .string("Tuesday afternoon, to finish the deck"))
        guard case .number(let seconds)? = casts[0].payload["valid_for_seconds"] else {
            Issue.record("the expected visit should expire")
            return
        }
        #expect(seconds > 86_400 && seconds <= 2 * 86_400)
        #expect(casts[1].payload["subject_id"] == .string("person:polly"))
        #expect(casts[1].payload["valid_for_seconds"] == nil)
        #expect(casts[1].epistemic.type == .reported)
        #expect(casts[1].source.kind == "mind")
        #expect(casts[1].causedBy.count == 1)
    }

    @Test("In the room, Beaky's performed turn is recorded in the world and the cursor moves")
    func performsInTheRoomAndRecords() async throws {
        let stub = StubWorld()
        await stub.putBeaky(on: .physicalSpeech)
        let percept = try makePercept(text: "Beaky, can you hear me?")
        await stub.script(connection: 0) { _ in
            [
                .snapshot(latestSequence: 20),
                .delta(sequence: 21, envelope: try self.envelope(for: percept)),
            ]
        }
        await stub.script(connection: 1) { _ in [] }
        let room = RecordingRoom()
        try await Harness.run(
            stub: stub,
            logger: logger,
            room: room,
            respondStreaming: { transcript, _ in
                AsyncStream { continuation in
                    #expect(transcript.first?.content.contains("in the room with you") == true)
                    continuation.yield("Loud and clear, April.")
                    continuation.yield("Bawk!")
                    continuation.finish()
                }
            },
            respond: { _, _ in
                Issue.record("the full-text path must not run for a turn in the room")
                return "unused"
            }
        ) { harness in
            try await harness.runUntil {
                let recorded = await stub.performances.count == 1
                let advanced = await harness.cursorAt() == 21
                return recorded && advanced
            }
        }

        let performance = try #require(await stub.performances.first)
        #expect(await stub.stageRequests.map(\.responseID) == [performance.intent.responseID])
        #expect(await room.spoken == ["Loud and clear, April.", "Bawk!"])
        #expect(performance.intent.text == "Loud and clear, April. Bawk!")
        #expect(performance.outcome.state == .performed)
        #expect(performance.outcome.providerReference == "animation:room")
        #expect(await stub.responses.isEmpty)
        #expect(await stub.acceptedTexts == ["Loud and clear, April. Bawk!"])
    }

    @Test("A decoding failure releases the session before the mind exits")
    func failedHeartbeatLogsOut() async throws {
        let stub = StubWorld()
        await stub.breakHeartbeat()
        try await Harness.run(
            stub: stub, logger: logger, logsIn: true, respond: { _, _ in "unused" }
        ) { harness in
            await #expect(throws: DecodingError.self) { try await harness.service.run() }
        }
        #expect(await stub.logouts == 1)
    }

    @Test("A mind logs in before it follows the world, carries its session, and logs out")
    func logsInBeforeFollowing() async throws {
        let stub = StubWorld()
        await stub.putBeaky(on: .physicalSpeech)
        let percept = try makePercept(text: "Beaky, are you logged in?")
        await stub.script(connection: 0) { _ in
            [
                .snapshot(latestSequence: 30),
                .delta(sequence: 31, envelope: try self.envelope(for: percept)),
            ]
        }
        await stub.script(connection: 1) { _ in [] }
        let room = RecordingRoom()
        try await Harness.run(
            stub: stub,
            logger: logger,
            room: room,
            respondStreaming: { _, _ in
                AsyncStream { continuation in
                    continuation.yield("Logged in and listening.")
                    continuation.finish()
                }
            },
            logsIn: true,
            respond: { _, _ in "unused" }
        ) { harness in
            try await harness.runUntil {
                let performed = await stub.performances.count == 1
                let beating = await stub.heartbeats >= 1
                return performed && beating
            }
        }

        let login = try #require(await stub.logins.first)
        #expect(login.regionID.rawValue == "region:home")
        #expect(login.instance.host == "test")
        let stagedWith = await stub.stageRequests.first?.sessionID
        let held = try #require(stagedWith)
        #expect(await stub.performances.first?.sessionID == held)
        #expect(await stub.logouts == 1)
    }

    @Test("A mind whose character is held elsewhere spectates until the world lets it in")
    func spectatesWhileHeldElsewhere() async throws {
        let stub = StubWorld()
        try await stub.beakyHeldElsewhere()
        await stub.script(connection: 0) { _ in [.snapshot(latestSequence: 40)] }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(
            stub: stub, logger: logger, logsIn: true, respond: { _, _ in "unused" }
        ) { harness in
            let run = Task { try await harness.service.run() }
            try await Task.sleep(for: .milliseconds(250))
            let loginsWhileHeld = await stub.logins.count
            #expect(loginsWhileHeld >= 2)
            #expect(await stub.connections.isEmpty)

            await stub.releaseBeaky()
            let deadline = ContinuousClock.now + .seconds(5)
            while await stub.connections.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            run.cancel()
            _ = try? await run.value
        }

        #expect(await stub.connections.count >= 1)
        #expect(await stub.logouts == 1)
    }

    @Test("Offered the floor in a scene, the mind answers the world with its own line")
    func takesATurnInAScene() async throws {
        let stub = StubWorld()
        let responseID = ResponseID.generated()
        let (scene, offerEnvelope) = try await stub.openScene(
            trigger: "What do you two think is in the box?", responseID: responseID)
        await stub.script(connection: 0) { _ in
            [.snapshot(latestSequence: 50), .delta(sequence: 51, envelope: offerEnvelope)]
        }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(
            stub: stub,
            logger: logger,
            logsIn: true,
            respond: { transcript, _ in
                let script = transcript.last?.content ?? ""
                #expect(
                    transcript.first?.content.contains("In the room with you and April: Mango")
                        == true)
                #expect(script.contains("April: What do you two think is in the box?"))
                #expect(script.hasSuffix("Beaky:"))
                return "Servos, I hope!"
            }
        ) { harness in
            try await harness.runUntil {
                let answered = await stub.sceneTurns.count == 1
                let advanced = await harness.cursorAt() == 51
                return answered && advanced
            }
        }

        let turn = try #require(await stub.sceneTurns.first)
        #expect(turn.responseID == responseID)
        #expect(turn.text == "Servos, I hope!")
        #expect(turn.sessionID != nil)
        #expect(await stub.responses.isEmpty)
        _ = scene
    }

    @Test("With a streaming model, a scene line reaches the world sentence by sentence")
    func streamsATurnInAScene() async throws {
        let stub = StubWorld()
        let responseID = ResponseID.generated()
        let (_, offerEnvelope) = try await stub.openScene(
            trigger: "What do you two think is in the box?", responseID: responseID)
        await stub.script(connection: 0) { _ in
            [.snapshot(latestSequence: 50), .delta(sequence: 51, envelope: offerEnvelope)]
        }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(
            stub: stub,
            logger: logger,
            respondStreaming: { _, _ in
                AsyncStream { continuation in
                    continuation.yield("Servos, I hope!")
                    continuation.yield("Or heat sinks again.")
                    continuation.finish()
                }
            },
            logsIn: true,
            respond: { _, _ in "unused" }
        ) { harness in
            try await harness.runUntil {
                let done = await stub.sceneTurns.count == 3
                let advanced = await harness.cursorAt() == 51
                return done && advanced
            }
        }

        let submissions = await stub.sceneTurns
        #expect(submissions.map(\.piece) == [0, 1, nil])
        #expect(submissions.map(\.text) == ["Servos, I hope!", "Or heat sinks again.", nil])
        #expect(submissions.allSatisfy { $0.responseID == responseID && $0.sessionID != nil })
        let scene = try #require(await stub.scenes.values.first)
        #expect(scene.turns.first?.text == "Servos, I hope! Or heat sinks again.")
    }

    @Test("An utterance the world put into a scene is not answered on its own")
    func sceneUtteranceIsLeftToTheScene() async throws {
        let stub = StubWorld()
        var percept = try makePercept(text: "Beaky, what is in the box?")
        percept.sceneID = .generated()
        let inScene = percept
        await stub.script(connection: 0) { _ in
            [
                .snapshot(latestSequence: 60),
                .delta(sequence: 61, envelope: try self.envelope(for: inScene)),
            ]
        }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(
            stub: stub, logger: logger,
            respond: { _, _ in
                Issue.record("the mind must not answer solo inside a scene")
                return "unused"
            }
        ) { harness in
            try await harness.runUntil { await harness.cursorAt() == 61 }
        }
        #expect(await stub.responses.isEmpty)
    }

    @Test("A restart after the world accepted a turn never makes Beaky say it twice")
    func replayAfterCrashIsRecognised() async throws {
        let stub = StubWorld()
        let percept = try makePercept(text: "Say something once")
        let delta = ServerSentFrame.delta(sequence: 21, envelope: try envelope(for: percept))
        // The first connection dies after the POST but before the cursor moves (the harness
        // fails the cursor write once); the second replays the same percept.
        await stub.script(connection: 0) { _ in [.snapshot(latestSequence: 20), delta] }
        await stub.script(connection: 1) { lastEventID in
            #expect(lastEventID == 20)
            return [delta]
        }
        await stub.script(connection: 2) { lastEventID in
            #expect(lastEventID == 21)
            return []
        }
        let phrasing = PhrasingCounter()
        try await Harness.run(
            stub: stub,
            logger: logger,
            failFirstCursorWrite: true,
            respond: { _, _ in "Once, phrased attempt \(await phrasing.next())" }
        ) { harness in
            try await harness.runUntil { await harness.cursorAt() == 21 }
        }

        let responses = await stub.responses
        #expect(responses.count == 2)
        #expect(Set(responses.map(\.responseID)).count == 1)
        #expect(responses.map(\.text) == ["Once, phrased attempt 1", "Once, phrased attempt 2"])
        #expect(await stub.acceptedTexts == ["Once, phrased attempt 1"])
    }

    @Test("A world outage retries the same consideration without moving the cursor")
    func worldOutageRetriesFromTheCursor() async throws {
        let stub = StubWorld()
        let percept = try makePercept(text: "Still there?")
        let delta = ServerSentFrame.delta(sequence: 31, envelope: try envelope(for: percept))
        await stub.script(connection: 0) { _ in [.snapshot(latestSequence: 30), delta] }
        await stub.script(connection: 1) { lastEventID in
            #expect(lastEventID == 30)
            return [delta]
        }
        await stub.script(connection: 2) { _ in [] }
        await stub.failNextResponse(status: .serviceUnavailable)
        try await Harness.run(stub: stub, logger: logger, respond: { _, _ in "Right here." }) {
            harness in
            try await harness.runUntil { await harness.cursorAt() == 31 }
        }

        #expect(await stub.responses.count == 2)
        #expect(await stub.acceptedTexts == ["Right here."])
    }

    @Test("Silence is a decision: the cursor moves and nothing is posted")
    func silenceAdvancesWithoutPosting() async throws {
        let stub = StubWorld()
        let percept = try makePercept(text: "…")
        await stub.script(connection: 0) { _ in
            [
                .snapshot(latestSequence: 40),
                .delta(sequence: 41, envelope: try self.envelope(for: percept)),
            ]
        }
        await stub.script(connection: 1) { _ in [] }
        try await Harness.run(stub: stub, logger: logger, respond: { _, _ in "[silence]" }) {
            harness in
            try await harness.runUntil { await harness.cursorAt() == 41 }
        }

        #expect(await stub.responses.isEmpty)
    }

    @Test("Thinking and delivering happen inside one turn's trace context")
    func deliveryRunsInsideTheTurnSpan() async throws {
        // Before agent.turn existed, the POST ran after agent.consider returned and started a
        // fresh root trace; Honeycomb showed Beaky's reply disconnected from April's message.
        let percept = try makePercept(text: "Are we tracing?")
        let consideration = WorldConsideration(
            worldSequence: 1, envelope: try envelope(for: percept), percept: percept)
        let responder = ContextRecordingResponder()
        let client = HTTPClient(eventLoopGroupProvider: .singleton)
        let service = WorldMindService(
            subscriber: WorldPerceptSubscriber(
                worldURL: URL(string: "http://localhost:1/world/v1")!,
                characterID: beaky,
                cursor: WorldAgentCursor(
                    stateDirectory: FileManager.default.temporaryDirectory
                        .appendingPathComponent("unused-\(UUID().uuidString)"),
                    worldURL: URL(string: "http://localhost:1/world/v1")!,
                    logger: logger
                ),
                logger: logger
            ),
            mind: CharacterMind(
                configuration: CharacterMind.Configuration(
                    persona: .text("You are Beaky."),
                    characterID: beaky,
                    personID: april,
                    maximumReplyAge: 3_600,
                    maximumContextTurns: 20,
                    modelTimeout: .seconds(5),
                    modelName: "test-model"
                ),
                respond: { _, _ in "Yes, together." },
                logger: logger
            ),
            responder: responder,
            client: client,
            logger: logger
        )

        try await service.handle(consideration)
        try await client.shutdown()

        #expect(await responder.sawTurnContext == true)
        #expect(await responder.submitted?.text == "Yes, together.")
    }

    // MARK: - Fixtures

    private func makePercept(text: String) throws -> PersonUtterancePercept {
        try PersonUtterancePercept(
            characterID: beaky,
            utterance: PersonUtterance(
                conversationID: ConversationID(validating: "conversation:april-beaky"),
                speakerID: april,
                addresseeIDs: [beaky],
                text: text,
                modality: .typed,
                source: .communicatorComposition,
                sourceID: SourceID(validating: "communicator:test"),
                occurredAt: Date(),
                confidence: 1,
                trace: W3CTraceContext(
                    traceparent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
            ),
            priorConversationItems: []
        )
    }

    private func envelope(for percept: PersonUtterancePercept) throws -> WorldEventEnvelope {
        try WorldEventEnvelope(
            occurredAt: percept.utterance.occurredAt,
            source: EventSource(id: percept.utterance.sourceID, kind: "test"),
            subjectIDs: [april, beaky],
            epistemic: EpistemicState(type: .reported, confidence: 1),
            payload: percept
        )
    }

    private func envelope(type: String) throws -> WorldEventEnvelope {
        try WorldEventEnvelope(
            type: WorldEventType(validating: type),
            occurredAt: Date(),
            source: EventSource(id: SourceID(validating: "test:other"), kind: "test"),
            subjectIDs: [],
            epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: [:]
        )
    }
}

// MARK: - Harness

/// A stub World on loopback, the mind wired to it, and a cursor in a scratch directory.
private struct Harness {
    let cursor: any WorldCursorStore
    let service: WorldMindService
    let client: HTTPClient

    /// Runs `body` with a live stub World and a mind pointed at it, then tears both down.
    static func run(
        stub: StubWorld,
        logger: Logger,
        failFirstCursorWrite: Bool = false,
        room: (any PhysicalSpeechStaging)? = nil,
        respondStreaming: CharacterMind.RespondStreaming? = nil,
        logsIn: Bool = false,
        houseAsks: HouseAsks? = nil,
        respond: @escaping CharacterMind.Respond,
        body: @escaping @Sendable (Harness) async throws -> Void
    ) async throws {
        try await stub.makeApplication().test(.live) { liveClient in
            let port = try #require(liveClient.port)
            let worldURL = URL(string: "http://localhost:\(port)/world/v1")!
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("world-mind-\(UUID().uuidString)")
            let durable = WorldAgentCursor(
                stateDirectory: directory, worldURL: worldURL, logger: logger)
            let cursor: any WorldCursorStore =
                failFirstCursorWrite ? CrashingCursor(wrapping: durable) : durable
            let client = HTTPClient(eventLoopGroupProvider: .singleton)
            let beaky = try EntityID(validating: "character:beaky")
            let responder = WorldResponder(
                client: client, quietClient: client, worldURL: worldURL, logger: logger)
            let session: WorldCharacterSession? =
                logsIn
                ? WorldCharacterSession(
                    client: responder,
                    characterID: beaky,
                    regionID: try EntityID(validating: "region:home"),
                    instance: CharacterMindInstance(host: "test", processID: 1),
                    heartbeatInterval: .milliseconds(50),
                    logger: logger
                )
                : nil
            let stage = room.map { room in
                CharacterMind.Stage(
                    stager: responder,
                    room: room,
                    respondStreaming: respondStreaming ?? { _, _ in AsyncStream { $0.finish() } },
                    session: { await session?.sessionID }
                )
            }
            let service = WorldMindService(
                subscriber: WorldPerceptSubscriber(
                    worldURL: worldURL,
                    characterID: beaky,
                    cursor: cursor,
                    logger: logger,
                    reconnectDelay: .milliseconds(20)
                ),
                mind: CharacterMind(
                    configuration: CharacterMind.Configuration(
                        persona: .text("You are Beaky."),
                        characterID: beaky,
                        personID: try EntityID(validating: "person:april"),
                        maximumReplyAge: 3_600,
                        maximumContextTurns: 20,
                        modelTimeout: .seconds(5),
                        modelName: "test-model",
                        houseAsks: { houseAsks }
                    ),
                    respond: respond,
                    respondStreaming: respondStreaming,
                    stage: stage,
                    logger: logger
                ),
                responder: responder,
                session: session,
                client: client,
                logger: logger,
                spectateDelay: .milliseconds(50)
            )
            try await body(Harness(cursor: cursor, service: service, client: client))
        }
    }

    func cursorAt() async -> Int64? {
        await cursor.current()
    }

    /// Runs the mind until `condition` holds (or 10 s pass), then stops it.
    func runUntil(_ condition: @escaping @Sendable () async -> Bool) async throws {
        let run = Task { try await service.run() }
        let deadline = ContinuousClock.now + .seconds(10)
        var satisfied = false
        while ContinuousClock.now < deadline {
            if await condition() {
                satisfied = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        run.cancel()
        _ = try? await run.value
        if !satisfied {
            Issue.record("Condition not met within 10 seconds")
        }
    }
}

/// Fails the first cursor write, simulating a crash between the world accepting a turn and the
/// mind recording that it did. Later writes go through.
private actor CrashingCursor: WorldCursorStore {
    private let wrapped: WorldAgentCursor
    private var hasCrashed = false

    init(wrapping: WorldAgentCursor) {
        wrapped = wrapping
    }

    func current() async -> Int64? {
        await wrapped.current()
    }

    func advance(to sequence: Int64) async throws {
        if !hasCrashed, await wrapped.current() != nil {
            hasCrashed = true
            throw CrashingCursorError.simulatedCrash
        }
        try await wrapped.advance(to: sequence)
    }
}

private enum CrashingCursorError: Error {
    case simulatedCrash
}

/// Records whether `submit` ran inside a span context (the turn's) rather than at top level.
private actor ContextRecordingResponder: WorldTurnResponding {
    private(set) var sawTurnContext = false
    private(set) var submitted: CharacterUtteranceIntent?

    func stage(
        _ request: CharacterStageRequest,
        in conversationID: ConversationID
    ) async throws -> CharacterStageResult {
        throw WorldResponderError.unavailable(status: 503)
    }

    func record(_ performance: CharacterPerformance) async throws -> WorldResponseOutcome {
        throw WorldResponderError.unavailable(status: 503)
    }

    func cast(_ event: WorldEventEnvelope) async throws {}

    func submit(_ turn: SceneTurnSubmission, to sceneID: SceneID) async throws -> SceneTurnResult {
        throw WorldResponderError.unavailable(status: 503)
    }

    func submit(_ intent: CharacterUtteranceIntent) async throws -> WorldResponseOutcome {
        sawTurnContext = ServiceContext.current != nil
        submitted = intent
        return .accepted(
            CharacterDeliveryOutcome(
                attemptID: .generated(),
                responseID: intent.responseID,
                route: .communicator,
                state: .accepted,
                occurredAt: intent.createdAt
            )
        )
    }
}

private actor PhrasingCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}

// MARK: - Stub World

enum ServerSentFrame: Sendable {
    case snapshot(latestSequence: Int64)
    case delta(sequence: Int64, envelope: WorldEventEnvelope)

    var text: String {
        get throws {
            switch self {
            case .snapshot(let latestSequence):
                return
                    "event: snapshot\nid: \(latestSequence)\ndata: {\"latest_sequence\":\(latestSequence)}\n\n"
            case .delta(let sequence, let envelope):
                var stamped = envelope
                stamped.worldSequence = sequence
                let payload = try WorldJSON.makeEncoder().encode(
                    WorldDelta(event: stamped, changedFacts: []))
                return
                    "event: delta\nid: \(sequence)\ndata: \(String(decoding: payload, as: UTF8.self))\n\n"
            }
        }
    }
}

/// Serves scripted `/world/v1/stream` connections and records `/responses` submissions.
actor StubWorld {
    typealias Script = @Sendable (Int64?) async throws -> [ServerSentFrame]

    private(set) var connections: [Int64?] = []
    private(set) var responses: [CharacterUtteranceIntent] = []
    /// What the mind learned from April and cast into the world.
    private(set) var casts: [WorldEventEnvelope] = []
    func noteCast(_ event: WorldEventEnvelope) { casts.append(event) }
    private(set) var performances: [CharacterPerformance] = []
    private(set) var stageRequests: [CharacterStageRequest] = []
    private(set) var sceneTurns: [SceneTurnSubmission] = []
    private(set) var scenes: [SceneID: Scene] = [:]
    private(set) var logins: [CharacterLoginRequest] = []

    /// A scene the world has opened with the floor offered to Beaky; returns the offer event.
    func openScene(trigger text: String, responseID: ResponseID) throws -> (
        Scene, WorldEventEnvelope
    ) {
        // The mind judges the floor's deadline against the wall clock, so the offer is made now
        // - a fixed date here is a test that starts failing an hour after that date.
        let now = Date()
        let beaky = try EntityID(validating: "character:beaky")
        let mango = try EntityID(validating: "character:mango")
        let trigger = SceneTrigger(
            kind: .personUtterance, eventID: .generated(), utteranceID: .generated(),
            speakerID: try EntityID(validating: "person:april"), addresseeID: beaky, text: text)
        let scene = try Scene(
            regionID: EntityID(validating: "region:home"),
            conversationID: ConversationID(validating: "conversation:april-house"),
            trigger: trigger, participants: [beaky, mango],
            floor: SceneFloor(
                characterID: beaky, responseID: responseID, offeredAt: now,
                deadline: now.addingTimeInterval(3_600)),
            openedAt: now)
        scenes[scene.sceneID] = scene
        let offer = SceneTurnOffer(
            sceneID: scene.sceneID, characterID: beaky, responseID: responseID,
            deadline: now.addingTimeInterval(3_600), trigger: trigger,
            participants: scene.participants, turns: [])
        let envelope = try WorldEventEnvelope(
            occurredAt: now,
            source: EventSource(id: SourceID(validating: "world:scenes"), kind: "world"),
            subjectIDs: [beaky], epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: offer)
        return (scene, envelope)
    }

    private func sceneTurn(_ submission: SceneTurnSubmission, sceneID: SceneID) throws -> (
        HTTPResponse.Status, Data
    ) {
        sceneTurns.append(submission)
        guard var scene = scenes[sceneID] else {
            return (.badRequest, Data(#"{"error":"invalid_request","message":"no scene"}"#.utf8))
        }
        guard var floor = scene.floor, floor.responseID == submission.responseID else {
            return (
                .conflict,
                try WorldJSON.makeEncoder().encode(
                    SceneTurnResult(disposition: .notYourTurn, scene: scene))
            )
        }
        if submission.piece != nil, let text = submission.text {
            // A sentence of a streamed line: kept on the floor, as the world does.
            floor.pieces.append(text)
            scene.floor = floor
            scenes[sceneID] = scene
            return (
                .accepted,
                try WorldJSON.makeEncoder().encode(
                    SceneTurnResult(disposition: .accepted, scene: scene))
            )
        }
        let line = SceneService.joinedLine(pieces: floor.pieces, last: submission.text)
        scene.turns.append(
            SceneTurn(
                characterID: submission.characterID, responseID: submission.responseID,
                text: line, offeredAt: scene.openedAt, answeredAt: scene.openedAt))
        scene.floor = nil
        scenes[sceneID] = scene
        return (
            .accepted,
            try WorldJSON.makeEncoder().encode(
                SceneTurnResult(disposition: .accepted, scene: scene))
        )
    }
    private var brokenHeartbeat = false
    func breakHeartbeat() { brokenHeartbeat = true }
    private(set) var heartbeats = 0
    private(set) var logouts = 0
    private var holder: CharacterSession?
    private var otherHolder: CharacterSession?

    /// Another mind holds Beaky until `releaseBeaky()`.
    func beakyHeldElsewhere() throws {
        let now = Date(timeIntervalSince1970: 1_789_300_000)
        otherHolder = try CharacterSession(
            characterID: EntityID(validating: "character:beaky"),
            regionID: EntityID(validating: "region:home"),
            instance: CharacterMindInstance(host: "laptop", processID: 7),
            loggedInAt: now, lastHeartbeatAt: now, expiresAt: now.addingTimeInterval(30))
    }

    func releaseBeaky() { otherHolder = nil }

    var heldSessionID: CharacterSessionID? { holder?.sessionID }

    private func login(_ request: CharacterLoginRequest) throws -> (HTTPResponse.Status, Data) {
        logins.append(request)
        if let otherHolder {
            return (
                .conflict,
                try WorldJSON.makeEncoder().encode(
                    CharacterLoginResult(disposition: .loggedInElsewhere, session: otherHolder))
            )
        }
        let now = Date(timeIntervalSince1970: 1_789_300_000)
        let session = try CharacterSession(
            characterID: EntityID(validating: "character:beaky"),
            regionID: request.regionID, instance: request.instance,
            loggedInAt: now, lastHeartbeatAt: now, expiresAt: now.addingTimeInterval(30))
        holder = session
        return (
            .ok,
            try WorldJSON.makeEncoder().encode(
                CharacterLoginResult(disposition: .loggedIn, session: session))
        )
    }

    private func heartbeat(_ reference: CharacterSessionReference) throws -> (
        HTTPResponse.Status, Data
    ) {
        guard let holder, holder.sessionID == reference.sessionID else {
            let error = #"{"error":"logged_in_elsewhere","message":"not live"}"#
            return (.conflict, Data(error.utf8))
        }
        heartbeats += 1
        if brokenHeartbeat { return (.ok, Data("{}".utf8)) }
        return (.ok, try WorldJSON.makeEncoder().encode(holder))
    }

    private func logout(_ reference: CharacterSessionReference) throws -> (
        HTTPResponse.Status, Data
    ) {
        guard var holder, holder.sessionID == reference.sessionID else {
            let error = #"{"error":"logged_in_elsewhere","message":"not live"}"#
            return (.conflict, Data(error.utf8))
        }
        logouts += 1
        holder.state = .loggedOut
        self.holder = nil
        return (.ok, try WorldJSON.makeEncoder().encode(holder))
    }
    private(set) var acceptedTexts: [String] = []
    private var scripts: [Int: Script] = [:]
    private var pendingFailure: HTTPResponse.Status?
    private var acceptedByResponseID: [ResponseID: ConversationItem] = [:]
    private var stageRoute: CharacterDeliveryRoute = .communicator
    private var stagedAttempts: [ResponseID: DeliveryAttemptID] = [:]

    /// Where this world puts Beaky when a mind asks for the stage.
    func putBeaky(on route: CharacterDeliveryRoute) {
        stageRoute = route
    }

    private func stage(_ request: CharacterStageRequest) throws -> (HTTPResponse.Status, Data) {
        stageRequests.append(request)
        let attemptID = stagedAttempts[request.responseID] ?? .generated()
        stagedAttempts[request.responseID] = attemptID
        let now = Date(timeIntervalSince1970: 1_789_200_000)
        let home = stageRoute == .physicalSpeech
        let decision = try CharacterDeliveryDecision(
            attemptID: attemptID,
            responseID: request.responseID,
            route: stageRoute,
            privacyMode: home ? .notApplicable : .private,
            reason: home ? .homeAndAudible : .presenceUncertain,
            decidedAt: now,
            presence: PersonPresence(
                personID: request.recipientID, state: home ? .home : .unknown,
                confidence: home ? 1 : 0, observedAt: now, validUntil: now,
                physicallyAudible: home, basis: .assumed)
        )
        let delivered = acceptedByResponseID[request.responseID] != nil
        let result = CharacterStageResult(
            disposition: delivered ? .alreadyDelivered : .decided, decision: decision)
        return (.ok, try WorldJSON.makeEncoder().encode(result))
    }

    private func perform(_ performance: CharacterPerformance) throws -> (
        HTTPResponse.Status, Data
    ) {
        performances.append(performance)
        guard stagedAttempts[performance.intent.responseID] == performance.attemptID else {
            let error = #"{"error":"invalid_request","message":"unstaged"}"#
            return (.badRequest, Data(error.utf8))
        }
        return try accept(performance.intent)
    }

    func script(connection index: Int, _ script: @escaping Script) {
        scripts[index] = script
    }

    func failNextResponse(status: HTTPResponse.Status) {
        pendingFailure = status
    }

    private func frames(for lastEventID: Int64?) async throws -> [ServerSentFrame] {
        let index = connections.count
        connections.append(lastEventID)
        guard let script = scripts[index] else { return [] }
        return try await script(lastEventID)
    }

    private func record(_ intent: CharacterUtteranceIntent) throws -> (HTTPResponse.Status, Data) {
        responses.append(intent)
        return try accept(intent)
    }

    private func accept(_ intent: CharacterUtteranceIntent) throws -> (HTTPResponse.Status, Data) {
        if let status = pendingFailure {
            pendingFailure = nil
            return (status, Data())
        }
        if let existing = acceptedByResponseID[intent.responseID] {
            guard existing.text == intent.text else {
                let error = #"{"error":"invalid_request","message":"identity reused"}"#
                return (.badRequest, Data(error.utf8))
            }
            return (.ok, try encodeResult(.duplicate, item: existing, intent: intent))
        }
        let item = try ConversationItem(
            conversationID: intent.conversationID,
            authorID: intent.characterID,
            authorKind: .character,
            text: intent.text,
            createdAt: intent.createdAt,
            responseID: intent.responseID
        )
        acceptedByResponseID[intent.responseID] = item
        acceptedTexts.append(intent.text)
        return (.accepted, try encodeResult(.accepted, item: item, intent: intent))
    }

    private func encodeResult(
        _ disposition: CharacterDeliveryDisposition,
        item: ConversationItem,
        intent: CharacterUtteranceIntent
    ) throws -> Data {
        try WorldJSON.makeEncoder().encode(
            CharacterDeliveryResult(
                disposition: disposition,
                outcome: CharacterDeliveryOutcome(
                    attemptID: .generated(),
                    responseID: intent.responseID,
                    route: .communicator,
                    state: .accepted,
                    occurredAt: intent.createdAt
                ),
                conversationItem: item
            )
        )
    }

    nonisolated func makeApplication() -> Application<RouterResponder<BasicRequestContext>> {
        let router = Router(context: BasicRequestContext.self)
        router.get("world/v1/stream") { request, _ in
            let lastEventID = request.headers.first { $0.name.canonicalName == "last-event-id" }
                .flatMap { Int64($0.value) }
            let frames = try await self.frames(for: lastEventID)
            return Response(
                status: .ok,
                headers: [.contentType: "text/event-stream; charset=utf-8"],
                body: ResponseBody { writer in
                    for frame in frames {
                        try await writer.write(ByteBuffer(string: try frame.text))
                    }
                    try await writer.finish(nil)
                }
            )
        }
        router.post("world/v1/characters/:characterID/login") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let login = try WorldJSON.makeDecoder().decode(CharacterLoginRequest.self, from: body)
            let (status, data) = try await self.login(login)
            return Response(
                status: status, headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
        }
        router.post("world/v1/characters/:characterID/heartbeat") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let reference = try WorldJSON.makeDecoder().decode(
                CharacterSessionReference.self, from: body)
            let (status, data) = try await self.heartbeat(reference)
            return Response(
                status: status, headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
        }
        router.post("world/v1/characters/:characterID/logout") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let reference = try WorldJSON.makeDecoder().decode(
                CharacterSessionReference.self, from: body)
            let (status, data) = try await self.logout(reference)
            return Response(
                status: status, headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
        }
        router.post("world/v1/scenes/:sceneID/turns") { request, context in
            let body = try await request.body.collect(upTo: 1_048_576)
            let submission = try WorldJSON.makeDecoder().decode(
                SceneTurnSubmission.self, from: body)
            let sceneID = try SceneID(validating: context.parameters.get("sceneID") ?? "")
            let (status, data) = try await self.sceneTurn(submission, sceneID: sceneID)
            return Response(
                status: status, headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
        }
        router.post("world/v1/conversations/:conversationID/stage") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let stageRequest = try WorldJSON.makeDecoder().decode(
                CharacterStageRequest.self, from: body)
            let (status, data) = try await self.stage(stageRequest)
            return Response(
                status: status,
                headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data))
            )
        }
        router.post("world/v1/conversations/:conversationID/performances") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let performance = try WorldJSON.makeDecoder().decode(
                CharacterPerformance.self, from: body)
            let (status, data) = try await self.perform(performance)
            return Response(
                status: status,
                headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data))
            )
        }
        router.post("world/v1/events") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let event = try WorldJSON.makeDecoder().decode(WorldEventEnvelope.self, from: body)
            await self.noteCast(event)
            return Response(
                status: .accepted, headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(string: "{}")))
        }
        router.post("world/v1/conversations/:conversationID/responses") { request, _ in
            let body = try await request.body.collect(upTo: 1_048_576)
            let intent = try WorldJSON.makeDecoder().decode(
                CharacterUtteranceIntent.self, from: body)
            let (status, data) = try await self.record(intent)
            return Response(
                status: status,
                headers: [.contentType: "application/json"],
                body: ResponseBody(byteBuffer: ByteBuffer(bytes: data))
            )
        }
        return Application(
            router: router,
            configuration: .init(address: .hostname("127.0.0.1", port: 0))
        )
    }
}

private actor RecordingRoom: PhysicalSpeechStaging {
    private(set) var spoken: [String] = []

    func perform(_ sentences: AsyncStream<String>) async throws -> String? {
        for await sentence in sentences {
            spoken.append(sentence)
        }
        return spoken.isEmpty ? nil : "animation:room"
    }
}
