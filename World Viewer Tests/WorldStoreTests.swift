import CreatureAppSupport
import Foundation
import Testing
import WorldCore

@testable import World_Viewer

@MainActor
@Suite("World Viewer store")
struct WorldStoreTests {
    private let conversationID = try! ConversationID(validating: "conversation:april-beaky")
    private let april = try! EntityID(validating: "person:april")
    private let beaky = try! EntityID(validating: "character:beaky")

    @Test("The health line names the contract and the migration, never a bare \"schema\"")
    func healthLine() {
        var health = WorldHealth(
            status: "ok", service: "creature-world", buildVersion: "0.62.0", mongodb: "ok",
            schemaVersion: 1, migrationVersion: 15)
        #expect(health.databaseLine == "MongoDB ok · contract v1 · migration 15")
        // An older World, or a database not ready: no migration to name.
        health.migrationVersion = nil
        health.mongodb = "unavailable"
        #expect(health.databaseLine == "MongoDB unavailable · contract v1")
    }

    @Test("A snapshot seeds facts and timers and the timeline is bounded to the newest events")
    func snapshotSeedsAndBounds() async throws {
        let total = WorldStore.maximumEvents + 50
        let history = try (1...total).map { try makeEvent(sequence: Int64($0)) }
        let fact = try makeFact()
        let world = ScriptedWorld(history: history)
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: Int64(total), facts: [fact], timers: [],
                    factsTruncated: false, timersTruncated: false)),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.streamState == .live && !store.events.isEmpty }

        #expect(store.facts == [fact])
        #expect(store.events.count == WorldStore.maximumEvents)
        #expect(store.events.first?.worldSequence == 51)
        #expect(store.events.last?.worldSequence == Int64(total))
        #expect(store.latestSequence == Int64(total))
        #expect(store.health?.buildVersion == "0.3.0")
    }

    @Test("A newer fact about the same thing replaces the older one as the delta arrives")
    func deltaSupersedesOlderFact() async throws {
        let assumed = try makeFact()
        var observed = try makeFact()
        observed.factID = .generated()
        observed.value = .string("home")
        observed.epistemic = try EpistemicState(type: .observed, confidence: 1)
        var unrelated = try makeFact()
        unrelated.factID = .generated()
        unrelated.predicate = "presence.physically_audible"
        let world = ScriptedWorld(history: [])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [assumed, unrelated], timers: [],
                    factsTruncated: false, timersTruncated: false)),
            .delta(WorldDelta(event: try makeEvent(sequence: 1), changedFacts: [observed])),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.events.count == 1 }

        #expect(store.facts == [unrelated, observed])
    }

    @Test("A fact whose window is still open stays; one whose window closed goes")
    func windowedFactsInDeltas() async throws {
        var stillTrue = try makeFact()
        stillTrue.predicate = "scene.last"
        stillTrue.validTo = Date().addingTimeInterval(3_600)
        var over = try makeFact()
        over.factID = .generated()
        over.predicate = "scene.previous"
        over.validTo = Date().addingTimeInterval(-1)
        let world = ScriptedWorld(history: [])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [], timers: [], factsTruncated: false,
                    timersTruncated: false)),
            .delta(
                WorldDelta(event: try makeEvent(sequence: 1), changedFacts: [stillTrue, over])),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.events.count == 1 }

        #expect(store.facts == [stillTrue])
    }

    @Test("A fact leaves the list when its window closes, with no refresh and no further delta")
    func factsExpireOnTheirOwn() async throws {
        // A Forget: nothing in the fact's place, valid for a moment.
        var forgotten = try makeFact()
        forgotten.value = .null
        forgotten.validTo = Date().addingTimeInterval(0.3)
        let world = ScriptedWorld(history: [])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [], timers: [], factsTruncated: false,
                    timersTruncated: false)),
            .delta(WorldDelta(event: try makeEvent(sequence: 1), changedFacts: [forgotten])),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.facts == [forgotten] }
        try await settle { store.facts.isEmpty }
    }

    @Test("A dropped stream resumes after the last sequence seen, without gaps or repeats")
    func resumesWithoutGap() async throws {
        let world = ScriptedWorld(history: [])
        let first = try makeEvent(sequence: 1)
        let second = try makeEvent(sequence: 2)
        let third = try makeEvent(sequence: 3)
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [], timers: [], factsTruncated: false,
                    timersTruncated: false)),
            .event(first), .event(second), .end,
        ])
        await world.script([.event(second), .event(third), .hold])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.events.count == 3 }

        #expect(store.events.map(\.worldSequence) == [1, 2, 3])
        #expect(await world.resumePoints == [nil, 2])
        #expect(store.streamState == .live)
    }

    @Test("A resnapshot_required frame reconnects without a resume point")
    func resnapshotsWhenAsked() async throws {
        let world = ScriptedWorld(history: [])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [], timers: [], factsTruncated: false,
                    timersTruncated: false)),
            .event(try makeEvent(sequence: 1)), .end,
        ])
        await world.script([.resnapshotRequired, .end])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 1, facts: [], timers: [], factsTruncated: false,
                    timersTruncated: false)),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { await world.resumePoints.count == 3 && store.streamState == .live }

        #expect(await world.resumePoints == [nil, 1, nil])
    }

    @Test("Beaky's turns are joined to the router's delivery record by response ID")
    func joinsDeliveries() async throws {
        let world = ScriptedWorld(history: [])
        await world.script([.hold])
        let question = try ConversationItem(
            conversationID: conversationID, authorID: april, authorKind: .person,
            text: "Are you there?", createdAt: Date(timeIntervalSince1970: 1_789_200_000),
            utteranceID: .generated())
        let responseID = ResponseID.generated()
        let answer = try ConversationItem(
            conversationID: conversationID, authorID: beaky, authorKind: .character,
            text: "Always.", createdAt: Date(timeIntervalSince1970: 1_789_200_001),
            responseID: responseID)
        let delivery = try makeDelivery(for: answer, responseID: responseID)
        await world.setConversation(items: [question, answer], deliveries: [delivery])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.conversationItems.count == 2 }

        #expect(store.deliveries[responseID] == delivery)
        #expect(store.deliveries.count == 1)
        #expect(store.conversationItems == [question, answer])
    }

    @Test("A conversation longer than a page is followed to its end, and grows from there")
    func longConversationsAreFollowedToTheEnd() async throws {
        let world = ScriptedWorld(history: [])
        await world.script([.hold])
        let conversationID = try ConversationID(validating: "conversation:april-house")
        var items: [ConversationItem] = []
        for index in 0..<(WorldViewerClient.maximumPageSize * 2 + 3) {
            items.append(
                try ConversationItem(
                    conversationID: conversationID, authorID: april, authorKind: .person,
                    text: "line \(index)",
                    createdAt: Date(timeIntervalSince1970: 1_789_200_000 + Double(index)),
                    utteranceID: .generated()))
        }
        await world.setConversation(items: items, deliveries: [])
        let store = makeStore(world)
        store.start()
        defer { store.stop() }
        try await settle {
            store.conversationItems.count == min(items.count, WorldStore.maximumConversationItems)
        }
        #expect(store.conversationItems.last?.text == "line \(items.count - 1)")

        // One more line: only it is fetched, and it lands at the end.
        let latest = try ConversationItem(
            conversationID: conversationID, authorID: april, authorKind: .person,
            text: "the newest", createdAt: Date(timeIntervalSince1970: 1_789_300_000),
            utteranceID: .generated())
        await world.setConversation(items: items + [latest], deliveries: [])
        await store.refreshConversation()
        #expect(store.conversationItems.last?.text == "the newest")
        #expect(store.conversationItems.count <= WorldStore.maximumConversationItems)
    }

    @Test("Every taught place and April's fix are held, past the snapshot's cap (#258)")
    func placesAreHeldWhole() async throws {
        // A made-up point in Kansas, never April's.
        let dentist = try Fact(
            factID: .generated(), subjectID: try EntityID(validating: "place:dentist"),
            predicate: WorldFacts.placeGeo,
            value: .object([
                "type": .string("Point"), "coordinates": .array([.number(-100), .number(40)]),
                "radius_m": .number(75), "fixes": .number(1),
                "taught_by": .string("mind:beaky"),
            ]),
            epistemic: EpistemicState(type: .inferred, confidence: 1),
            validFrom: Date(timeIntervalSince1970: 1_789_200_000), derivedFrom: [],
            producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
        let there = try Fact(
            factID: .generated(), subjectID: april, predicate: WorldFacts.presencePlace,
            value: .string("place:dentist"),
            epistemic: EpistemicState(type: .inferred, confidence: 0.9),
            validFrom: Date(timeIntervalSince1970: 1_789_200_000), derivedFrom: [],
            producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
        let world = ScriptedWorld(history: [])
        await world.hold(whole: [dentist, there])
        // The snapshot is capped, and the dentist's pin is not in it.
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [try makeFact()], timers: [],
                    factsTruncated: true, timersTruncated: false)),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.streamState == .live }

        #expect(TaughtPlace.all(in: store.facts).map(\.name) == ["Dentist"])
        #expect(PlacePresence.april(in: store.facts)?.name == "Dentist")
        #expect(store.facts.count == 3)
    }

    @Test("A place April drops on the map goes to the world as her placement (#258)")
    func moveSendsThePlacement() async throws {
        let world = ScriptedWorld(history: [])
        let store = makeStore(world)
        // A made-up point in Kansas, never April's.
        let gym = TaughtPlace(
            id: try EntityID(validating: "place:gym"), latitude: 40.002, longitude: -100,
            radius: 90, fixes: 2, teacher: "Beaky", since: Date())
        #expect(await store.move(gym))
        #expect(
            await world.pins[gym.id]
                == PlacePlacement(
                    latitude: 40.002, longitude: -100, radius: 90, placedBy: "wizard:april"))
        #expect(store.lastError == nil)
    }

    // MARK: - Helpers

    private func makeStore(_ world: ScriptedWorld) -> WorldStore {
        let defaults = UserDefaults(suiteName: "WorldStoreTests.\(UUID().uuidString)")!
        let connection = WorldViewerConnection(defaults: defaults, keyStore: nil)
        return WorldStore(connection: connection, reconnectDelay: .zero) {
            ScriptedScryer(world: world)
        }
    }

    private func settle(
        timeout: Duration = .seconds(5), until condition: @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !(await condition()) {
            guard clock.now < deadline else {
                Issue.record("The store did not settle within \(timeout)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeEvent(sequence: Int64) throws -> WorldEventEnvelope {
        try WorldEventEnvelope(
            type: WorldEventType(validating: "test.observed"),
            occurredAt: Date(timeIntervalSince1970: 1_789_200_000 + Double(sequence)),
            receivedAt: Date(timeIntervalSince1970: 1_789_200_000.25 + Double(sequence)),
            worldSequence: sequence,
            source: EventSource(id: SourceID(validating: "test:viewer"), kind: "test"),
            subjectIDs: [april],
            epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: ["sequence": .number(Double(sequence))]
        )
    }

    private func makeQuiet(
        _ predicate: String, _ value: WorldJSONValue, from start: Date, until end: Date?
    ) throws -> Fact {
        try Fact(
            factID: .generated(), subjectID: try EntityID(validating: "house:test"),
            predicate: predicate, value: value,
            epistemic: EpistemicState(type: .reported, confidence: 1),
            validFrom: start, validTo: end, derivedFrom: [],
            producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
    }

    @Test(
        "A quiet hour shows with its reason and its end, past the snapshot's cap, and can be ended (#356)"
    )
    func quietHoursShowAndEnd() async throws {
        let now = Date()
        let end = now.addingTimeInterval(3_600)
        let quiet = try makeQuiet(
            WorldFacts.camerasQuiet, .string("the gutters are being cleaned"), from: now, until: end
        )
        let world = ScriptedWorld(history: [])
        await world.hold(whole: [quiet])
        await world.script([
            .snapshot(
                WorldSnapshot(
                    latestSequence: 0, facts: [try makeFact()], timers: [],
                    factsTruncated: true, timersTruncated: false)),
            .hold,
        ])
        let store = makeStore(world)

        store.start()
        defer { store.stop() }
        try await settle { store.streamState == .live }

        let active = try #require(store.activeQuiets.first)
        #expect(store.activeQuiets.count == 1)
        #expect(active.kind.title == "Cameras")
        #expect(active.reason == "the gutters are being cleaned")
        #expect(active.until == end)

        await store.forget(active.house, active.kind.predicate)
        #expect(await world.forgotten == ["house:test \(WorldFacts.camerasQuiet)"])
        #expect(store.lastError == nil)
    }

    @Test("A quiet that has run out, or was ended, isn't on (#356)")
    func onlyQuietsInForceCount() throws {
        let now = Date()
        let hourAgo = now.addingTimeInterval(-3_600)
        let past = try makeQuiet(
            WorldFacts.camerasQuiet, .string("a nap"), from: hourAgo, until: now)
        let ended = try makeQuiet(
            WorldFacts.gamesQuiet, .null, from: now, until: now.addingTimeInterval(1))
        #expect(ActiveQuiet.among([past, ended, try makeFact()], at: now).isEmpty)

        let open = try makeQuiet(
            WorldFacts.gamesQuiet, .string("a movie"), from: hourAgo, until: nil)
        let active = ActiveQuiet.among([past, open], at: now)
        #expect(active.map(\.kind.title) == ["Games"])
        #expect(active.first?.until == nil)
    }

    private func makeFact() throws -> Fact {
        try Fact(
            factID: .generated(), subjectID: april, predicate: "presence.state",
            value: .string("unknown"),
            epistemic: EpistemicState(type: .inferred, confidence: 0.5),
            validFrom: Date(timeIntervalSince1970: 1_789_200_000), derivedFrom: [],
            producer: FactProducer(kind: "reducer", id: "presence", version: "1"))
    }

    private func makeDelivery(for item: ConversationItem, responseID: ResponseID) throws
        -> CharacterDeliveryRecord
    {
        let intent = try CharacterUtteranceIntent(
            responseID: responseID, conversationID: conversationID, characterID: beaky,
            recipientID: april, text: item.text, urgency: 0.5, createdAt: item.createdAt)
        let presence = try PersonPresence(
            personID: april, state: .unknown, confidence: 0, observedAt: item.createdAt,
            validUntil: item.createdAt, physicallyAudible: false)
        let decision = try CharacterDeliveryDecision(
            responseID: responseID, route: .communicator, privacyMode: .private,
            reason: .presenceUncertain, decidedAt: item.createdAt, presence: presence)
        return CharacterDeliveryRecord(
            intent: intent, decision: decision, outcome: nil, conversationItem: item)
    }
}

/// One scripted connection to the world stream: frames in order, then either the stream ends
/// (as it does after `resnapshot_required` or a World restart) or stays open.
enum ScriptedFrame {
    case snapshot(WorldSnapshot)
    case event(WorldEventEnvelope)
    case delta(WorldDelta)
    case resnapshotRequired
    case end
    case hold
}

actor ScriptedWorld {
    let history: [WorldEventEnvelope]
    private var connections: [[ScriptedFrame]] = []
    private(set) var resumePoints: [Int64?] = []
    private var items: [ConversationItem] = []
    private var deliveries: [CharacterDeliveryRecord] = []
    /// Where the Viewer asked the world to keep each place it moved.
    private(set) var pins: [EntityID: PlacePlacement] = [:]
    /// What the Viewer asked the world to forget, as "subject predicate".
    private(set) var forgotten: [String] = []
    /// Every current fact, for a read by predicate: more than a snapshot carries.
    private(set) var whole: [Fact] = []

    init(history: [WorldEventEnvelope]) {
        self.history = history
    }

    func script(_ frames: [ScriptedFrame]) {
        connections.append(frames)
    }

    func setConversation(items: [ConversationItem], deliveries: [CharacterDeliveryRecord]) {
        self.items = items
        self.deliveries = deliveries
    }

    func conversation() -> ([ConversationItem], [CharacterDeliveryRecord]) {
        (items, deliveries)
    }

    func pin(_ place: EntityID, _ placement: PlacePlacement) {
        pins[place] = placement
    }

    func forget(_ subjectID: EntityID, _ predicate: String) {
        forgotten.append("\(subjectID.rawValue) \(predicate)")
    }

    func hold(whole facts: [Fact]) {
        whole = facts
    }

    func nextConnection(resumingAfter sequence: Int64?) -> [ScriptedFrame] {
        resumePoints.append(sequence)
        guard !connections.isEmpty else { return [.hold] }
        return connections.removeFirst()
    }

    func page(after sequence: Int64, limit: Int) -> WorldEventPage {
        let remaining = history.filter { ($0.worldSequence ?? 0) > sequence }
        let events = Array(remaining.prefix(limit))
        return WorldEventPage(
            events: events, nextSequence: events.last?.worldSequence ?? sequence,
            hasMore: remaining.count > events.count)
    }
}

struct ScriptedScryer: WorldScrying {
    let world: ScriptedWorld

    func health() async throws -> WorldHealth {
        WorldHealth(
            status: "ok", service: "creature-world", buildVersion: "0.3.0", mongodb: "ok",
            schemaVersion: 1)
    }

    func events(after sequence: Int64, limit: Int) async throws -> WorldEventPage {
        await world.page(after: sequence, limit: limit)
    }

    func facts(limit: Int) async throws -> WorldFactPage {
        WorldFactPage(facts: [], nextFactID: nil, hasMore: false)
    }

    func facts(predicatePrefix prefix: String, after factID: FactID?, limit: Int) async throws
        -> WorldFactPage
    {
        WorldFactPage(
            facts: await world.whole.filter { $0.predicate.hasPrefix(prefix) }, nextFactID: nil,
            hasMore: false)
    }

    func timers(limit: Int) async throws -> WorldTimerPage {
        WorldTimerPage(timers: [], nextTimerID: nil, hasMore: false)
    }

    /// Pages as the world does: oldest first, `limit` at a time, after a given item.
    func conversationItems(
        in conversationID: ConversationID, after itemID: ConversationItemID?, limit: Int
    ) async throws -> ConversationItemPage {
        var items = await world.conversation().0
        if let itemID, let index = items.firstIndex(where: { $0.itemID == itemID }) {
            items = Array(items[(index + 1)...])
        }
        let page = Array(items.prefix(limit))
        return ConversationItemPage(
            items: page, nextItemID: page.last?.itemID, hasMore: items.count > limit)
    }

    func deliveries(in conversationID: ConversationID, limit: Int) async throws
        -> CharacterDeliveryPage
    {
        CharacterDeliveryPage(
            deliveries: await world.conversation().1, nextResponseID: nil, hasMore: false)
    }

    func characters() async throws -> CharacterSessionPage {
        CharacterSessionPage(sessions: [])
    }

    func scenes(limit: Int) async throws -> ScenePage {
        ScenePage(scenes: [])
    }

    func factKinds() async throws -> FactKindPage { FactKindPage(kinds: []) }

    func entity(_ entityID: EntityID) async throws -> EntityPage {
        EntityPage(entityID: entityID, facts: [], linkedFrom: [], events: [])
    }

    func explain(_ factID: FactID) async throws -> FactExplanation? { nil }

    func filings(limit: Int) async throws -> [WorldEventEnvelope] { [] }

    func houseScenes() async throws -> HouseScenePage { HouseScenePage(scenes: []) }

    func filingReview(_ filing: EventID) async throws -> FilingReview {
        throw WorldConversationClientError.unexpectedResponse
    }

    func perspective(of characterID: EntityID, mentionedIn words: String?) async throws
        -> CharacterPerspective
    {
        CharacterPerspective(
            characterID: characterID, facts: [], factMeanings: [:], recentHappenings: [])
    }

    func worldFrames(resumeAfter sequence: Int64?) throws -> WorldStreamFrames {
        let world = world
        return WorldStreamFrames { continuation in
            let task = Task {
                for frame in await world.nextConnection(resumingAfter: sequence) {
                    switch frame {
                    case .snapshot(let snapshot): continuation.yield(.snapshot(snapshot))
                    case .event(let event): continuation.yield(.event(event))
                    case .delta(let delta): continuation.yield(.delta(delta))
                    case .resnapshotRequired: continuation.yield(.resnapshotRequired)
                    case .end: continuation.finish()
                    case .hold: return
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func conversationUpdates(in conversationID: ConversationID) throws
        -> WorldConversationUpdateStream
    {
        WorldConversationUpdateStream { _ in }
    }
}

/// The scripted world takes a place moved on the map; it has no glossary, filings, or scenes to
/// change.
extension ScriptedScryer: WorldCasting {
    func setFactKind(
        _ predicate: String, meaning: String, audience: FactAudience?, by wizard: String
    ) async throws -> FactKind {
        throw WorldConversationClientError.unexpectedResponse
    }

    func forget(_ subjectID: EntityID, _ predicate: String, by wizard: String) async throws {
        await world.forget(subjectID, predicate)
    }

    func applyFiling(_ filing: EventID, _ selection: FilingSelection) async throws
        -> FilingApplyResult
    {
        throw WorldConversationClientError.unexpectedResponse
    }

    func setHouseScene(_ name: String, description: String, askable: Bool, by wizard: String)
        async throws -> HouseScene
    {
        throw WorldConversationClientError.unexpectedResponse
    }

    func pinPlace(_ place: EntityID, _ placement: PlacePlacement) async throws {
        await world.pin(place, placement)
    }
}
