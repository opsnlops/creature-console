import Foundation
import Logging
import Testing
import WorldCore

@testable import creature_world

private let mongoTestURI = TestDatabase.uri

/// About one meter of latitude, in degrees.
private let meter = 1 / 111_195.0

/// Whose fix says where April is (#310): the choice, apart from the store.
@Suite("The car's fix or the phone's")
struct PlaceFixChoiceTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    /// A fix `north` meters from a made-up point in Kansas, `minutesAgo` before now.
    private func fix(north: Double = 0, accuracy: Double = 5, minutesAgo: Double) -> PhoneFix {
        PhoneFix(
            latitude: 39 + north * meter, longitude: -99, accuracy: accuracy,
            at: now.addingTimeInterval(-minutesAgo * 60))
    }

    @Test("Driving, the car's fix says where she is, wherever the phone is")
    func driving() {
        let car = fix(minutesAgo: 1)
        let chosen = PlaceFixes.choose(
            phone: fix(north: 2_000, accuracy: 40, minutesAgo: 0), car: car, driving: true,
            at: now)
        #expect(chosen?.source == .car && chosen?.fix == car)
    }

    @Test("Parked recently, the car's park fix outlasts a phone fix near it")
    func parkedRecently() {
        let car = fix(minutesAgo: 90)
        let phone = fix(north: 60, accuracy: 40, minutesAgo: 0)
        #expect(PlaceFixes.choose(phone: phone, car: car, driving: false, at: now)?.source == .car)
    }

    @Test("Parked recently, a phone fix well away from the car counts: she walked off")
    func walkedAway() {
        let car = fix(minutesAgo: 30)
        let phone = fix(north: 400, accuracy: 40, minutesAgo: 0)
        let chosen = PlaceFixes.choose(phone: phone, car: car, driving: false, at: now)
        #expect(chosen?.source == .phone && chosen?.fix == phone)
        // An older phone fix, from before the car parked, never does.
        let before = fix(north: 400, accuracy: 40, minutesAgo: 31)
        #expect(PlaceFixes.choose(phone: before, car: car, driving: false, at: now)?.source == .car)
    }

    @Test("The car off a while - after a flight - the phone says where she is")
    func offAWhile() {
        let car = fix(minutesAgo: 121)
        let phone = fix(north: 20, accuracy: 40, minutesAgo: 1)
        #expect(
            PlaceFixes.choose(phone: phone, car: car, driving: false, at: now)?.source == .phone)
        // Even if the car's state says it is still driving: a car silent that long says nothing.
        #expect(
            PlaceFixes.choose(phone: phone, car: car, driving: true, at: now)?.source == .phone)
    }

    @Test("No car, the phone's while fresh; neither, nothing")
    func noCar() {
        let phone = fix(accuracy: 40, minutesAgo: 10)
        #expect(PlaceFixes.choose(phone: phone, car: nil, driving: false, at: now)?.fix == phone)
        let stale = fix(accuracy: 40, minutesAgo: 16)
        #expect(PlaceFixes.choose(phone: stale, car: nil, driving: false, at: now) == nil)
        #expect(PlaceFixes.choose(phone: nil, car: nil, driving: false, at: now) == nil)
        // Only the car, parked recently: the car's.
        #expect(
            PlaceFixes.choose(phone: nil, car: fix(minutesAgo: 60), driving: false, at: now)?
                .source == .car)
    }

    @Test("A fix that arrives more than fifteen minutes late is history")
    func stale() throws {
        var event = try WorldEventEnvelope(
            type: HouseEvents.personLocated, occurredAt: now,
            source: EventSource(
                id: try SourceID(validating: "car:hopper"), kind: CarEvents.sourceKind,
                sourceEventID: UUID().uuidString),
            subjectIDs: [try EntityID(validating: "person:april")],
            epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: ["latitude": .number(39), "longitude": .number(-99)])
        #expect(!PlaceFixes.isStale(event))
        event.receivedAt = now.addingTimeInterval(14 * 60)
        #expect(!PlaceFixes.isStale(event))
        event.receivedAt = now.addingTimeInterval(16 * 60)
        #expect(PlaceFixes.isStale(event))
    }
}

/// What the car's events become (#310).
@Suite("The car's fixes and whether it is driving")
struct CarReducerTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let hopper = try! SourceID(validating: "car:hopper")

    private func event(_ type: WorldEventType, subject: String, kind: String = CarEvents.sourceKind)
        throws -> WorldEventEnvelope
    {
        try WorldEventEnvelope(
            type: type, occurredAt: now,
            source: EventSource(
                id: kind == CarEvents.sourceKind
                    ? hopper : try SourceID(validating: "home-assistant:person-april"),
                kind: kind, sourceEventID: UUID().uuidString),
            subjectIDs: [try EntityID(validating: subject)],
            epistemic: EpistemicState(type: .observed, confidence: 1),
            payload: [
                "latitude": .number(39), "longitude": .number(-99), "accuracy_m": .number(4),
            ])
    }

    @Test("A car's fix is kept apart from the phone's, with no end and the car's source")
    func carFix() throws {
        let car = try HouseReducer().reduce(
            try event(HouseEvents.personLocated, subject: "person:april"))
        let fact = try #require(car.changedFacts.first)
        #expect(car.changedFacts.count == 1)
        #expect(fact.predicate == WorldFacts.locationCarGPS)
        #expect(fact.validTo == nil)
        #expect(fact.origin == hopper)
        #expect(PhoneFix(fact)?.accuracy == 4)

        let phone = try HouseReducer().reduce(
            try event(
                HouseEvents.personLocated, subject: "person:april", kind: HouseEvents.sourceKind))
        let phoneFact = try #require(phone.changedFacts.first)
        #expect(phoneFact.predicate == WorldFacts.locationGPS)
        #expect(phoneFact.validTo == now.addingTimeInterval(HouseReducer.fixLifetime))
    }

    @Test("Starting a trip, the car is driving; parked, it is not")
    func driving() throws {
        let started = try CarReducer().reduce(
            try event(CarEvents.tripStarted, subject: "character:hopper"))
        let fact = try #require(started.changedFacts.first)
        #expect(fact.subjectID.rawValue == "character:hopper")
        #expect(fact.predicate == WorldFacts.carDriving && fact.value == .bool(true))
        #expect(fact.origin == hopper)
        let parked = try CarReducer().reduce(
            try event(CarEvents.parked, subject: "character:hopper"))
        #expect(parked.changedFacts.first?.value == .bool(false))
    }

    @Test("Neither is ever told to a mind")
    func worldOnly() {
        #expect(WorldKnowledgeLimits.worldOnlyPredicates.contains(WorldFacts.locationCarGPS))
        #expect(WorldKnowledgeLimits.worldOnlyPredicates.contains(WorldFacts.carDriving))
    }
}

/// The car and the phone against the store (#310). Each run's places sit at a point of its own
/// in Kansas, made up and never April's (the repository is public), and its car has a source of
/// its own: the shared test database holds other runs' cars.
@Suite(
    "April's car at a place, in MongoDB",
    .enabled(if: mongoTestURI != nil, "Set MONGODB_TEST_URI to run MongoDB integration tests"))
struct CarFixMongoTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private struct Harness {
        let persistence: MongoWorldPersistence
        let world: World
        let inference: PlaceInferenceRule
        let teaching: PlaceTeachingRule
        let april: EntityID
        let hopper: EntityID
        let car: SourceID
        let shop: EntityID
        let grocer: EntityID
        let latitude: Double
        let longitude: Double
        let now: Date

        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

        func pin(_ place: EntityID, north: Double = 0, radius: Double = 30) async throws {
            let fact = try Fact(
                subjectID: place, predicate: WorldFacts.placeGeo,
                value: PlacePin(
                    latitude: latitude + north * meter, longitude: longitude, radius: radius,
                    fixes: 1, taughtBy: "mind:beaky", placedBy: "wizard:april"
                ).value,
                epistemic: EpistemicState(type: .reported, confidence: 1),
                validFrom: now.addingTimeInterval(-86_400), derivedFrom: [],
                producer: FactProducer(kind: "test", id: "places", version: "1"))
            try await persistence.facts.save(fact)
            try await persistence.facts.supersede(by: fact)
        }

        /// The event, accepted by the world, then heard by both rules - arriving `lateBy`
        /// minutes after it happened.
        func send(_ event: WorldEventEnvelope, lateBy: Double = 0) async throws {
            _ = try await world.accept(event)
            var heard = event
            heard.receivedAt = event.occurredAt.addingTimeInterval(lateBy * 60)
            try await inference.heard(heard)
            try await teaching.heard(heard)
        }

        /// A fix `north` meters from this run's point: the car's, or the phone's.
        func fix(
            north: Double, minutes: Double, fromCar: Bool, accuracy: Double? = nil,
            lateBy: Double = 0
        ) async throws {
            try await send(
                try WorldEventEnvelope(
                    type: HouseEvents.personLocated, occurredAt: at(minutes),
                    source: fromCar
                        ? EventSource(
                            id: car, kind: CarEvents.sourceKind, sourceEventID: UUID().uuidString)
                        : EventSource(
                            id: try SourceID(validating: "home-assistant:person-april"),
                            kind: HouseEvents.sourceKind, sourceEventID: UUID().uuidString),
                    subjectIDs: [april], epistemic: EpistemicState(type: .observed, confidence: 1),
                    payload: [
                        "latitude": .number(latitude + north * meter),
                        "longitude": .number(longitude),
                        "accuracy_m": .number(accuracy ?? (fromCar ? 4 : 40)),
                    ]),
                lateBy: lateBy)
        }

        func car(_ type: WorldEventType, minutes: Double, lateBy: Double = 0) async throws {
            try await send(
                try WorldEventEnvelope(
                    type: type, occurredAt: at(minutes),
                    source: EventSource(
                        id: car, kind: CarEvents.sourceKind, sourceEventID: UUID().uuidString),
                    subjectIDs: [hopper], epistemic: EpistemicState(type: .observed, confidence: 1),
                    payload: [:]),
                lateBy: lateBy)
        }

        func house(_ type: WorldEventType, minutes: Double) async throws {
            _ = try await world.accept(
                try WorldEventEnvelope(
                    type: type, occurredAt: at(minutes),
                    source: EventSource(
                        id: try SourceID(validating: "home-assistant:person-april"),
                        kind: HouseEvents.sourceKind, sourceEventID: UUID().uuidString),
                    subjectIDs: [april],
                    epistemic: EpistemicState(type: .observed, confidence: 1),
                    payload: ["entity_id": .string("person.april")]))
        }

        /// Where the world has her, `minutes` on.
        func place(_ minutes: Double) async throws -> EntityID? {
            try await persistence.facts.currentFacts(
                subjectID: april, at: at(minutes).addingTimeInterval(0.5)
            )
            .first { $0.predicate == WorldFacts.presencePlace && $0.value != .null }
            .flatMap { WorldFacts.link(in: $0.value) }
        }
    }

    private func harness() async throws -> Harness {
        let persistence = try await MongoWorldPersistence.connect(
            to: try #require(mongoTestURI), logger: .init(label: "car-fix-tests"))
        let world = World(
            eventStore: persistence.events, factStore: persistence.facts,
            reducers: [GivenFactReducer(), HouseReducer(), CarReducer()],
            clock: ManualWorldClock(now: now))
        let suffix = UUID().uuidString.lowercased()
        let h = Harness(
            persistence: persistence, world: world,
            inference: PlaceInferenceRule(facts: persistence.facts) {
                _ = try await world.accept($0)
            },
            teaching: PlaceTeachingRule(facts: persistence.facts) {
                _ = try await world.accept($0)
            },
            april: try EntityID(validating: "person:april-\(suffix)"),
            hopper: try EntityID(validating: "character:hopper-\(suffix)"),
            car: try SourceID(validating: "car:hopper-\(suffix)"),
            shop: try EntityID(validating: "place:taco-shop-\(suffix)"),
            grocer: try EntityID(validating: "place:grocer-\(suffix)"),
            latitude: Double.random(in: 37.5...39.5), longitude: Double.random(in: -101...(-98)),
            now: now)
        // She is out: the house saw her leave. Two small places 120 m apart.
        try await h.house(HouseEvents.personLeft, minutes: -30)
        try await h.pin(h.shop)
        try await h.pin(h.grocer, north: 120, radius: 75)
        return h
    }

    @Test("Driving past a place is not arriving; parking at it is")
    func driveByThenPark() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.fix(north: -2_000, minutes: 1, fromCar: true)
        // Right past the grocer, still driving.
        try await h.fix(north: 120, minutes: 2, fromCar: true)
        #expect(try await h.place(2) == nil)
        // Parks at the taco shop: the fix a moment before the car says it parked.
        try await h.fix(north: 5, minutes: 10, fromCar: true)
        #expect(try await h.place(10) == nil)
        try await h.car(CarEvents.parked, minutes: 10.5)
        #expect(try await h.place(10.5) == h.shop)
    }

    @Test("The park fix places her when it lands after the car said it parked")
    func parkFixLandsSecond() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.car(CarEvents.parked, minutes: 10.5)
        try await h.fix(north: 5, minutes: 10, fromCar: true)
        #expect(try await h.place(10) == h.shop)
    }

    @Test("Parked, the phone's fixes near the car are held; well away, or hours on, they count")
    func phoneHeldThenCounts() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.fix(north: 5, minutes: 10, fromCar: true)
        try await h.car(CarEvents.parked, minutes: 10.5)
        #expect(try await h.place(10.5) == h.shop)
        // The phone, 40 m unsure, puts her nearer the grocer's pin: held, the car knows better.
        try await h.fix(north: 75, minutes: 20, fromCar: false)
        #expect(try await h.place(20) == h.shop)
        // Two and a half hours on, the car silent all along: the phone counts again.
        try await h.fix(north: 115, minutes: 160, fromCar: false)
        #expect(try await h.place(160) == h.grocer)
    }

    @Test("Parked, a phone fix far from the car counts at once: she walked off")
    func walksOff() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.fix(north: 5, minutes: 10, fromCar: true)
        try await h.car(CarEvents.parked, minutes: 10.5)
        try await h.fix(north: 1_500, minutes: 30, fromCar: false)
        #expect(try await h.place(30) == nil)
    }

    @Test("Driving, the phone is held, and driving away from where she was ends it")
    func drivesAway() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.fix(north: 0, minutes: 0, fromCar: false, accuracy: 10)
        #expect(try await h.place(0) == h.shop)
        try await h.car(CarEvents.tripStarted, minutes: 5)
        try await h.fix(north: 10, minutes: 5.5, fromCar: true)
        #expect(try await h.place(5.5) == h.shop)
        // The phone, left behind or lagging, says the grocer: held.
        try await h.fix(north: 120, minutes: 6, fromCar: false, accuracy: 10)
        #expect(try await h.place(6) == h.shop)
        try await h.fix(north: 900, minutes: 7, fromCar: true)
        #expect(try await h.place(7) == nil)
    }

    @Test("A drive's backlog, sent once the car is home again, places no one")
    func staleBacklog() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        // The trip home is told live; the stop at the taco shop before it only arrives later.
        try await h.car(CarEvents.tripStarted, minutes: 60)
        try await h.fix(north: 900, minutes: 61, fromCar: true)
        try await h.car(CarEvents.tripStarted, minutes: 0, lateBy: 100)
        try await h.fix(north: 120, minutes: 2, fromCar: true, lateBy: 100)
        try await h.fix(north: 5, minutes: 10, fromCar: true, lateBy: 100)
        try await h.car(CarEvents.parked, minutes: 10.5, lateBy: 100)
        #expect(try await h.place(10.5) == nil)
        #expect(try await h.place(61) == nil)
        // Recorded all the same, at its true time.
        let held = try await h.persistence.facts.fact(
            of: h.april, WorldFacts.locationCarGPS, at: h.at(11))
        #expect(held?.validFrom == h.at(10))
    }

    @Test("A park told late, the car still there - its signal lost in a garage - places her")
    func lateParkStillTrue() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.fix(north: 5, minutes: 10, fromCar: true, lateBy: 25)
        try await h.car(CarEvents.parked, minutes: 10.5, lateBy: 25)
        #expect(try await h.place(10.5) == h.shop)
        // A phone fix told late is never news.
        try await h.fix(north: 1_500, minutes: 20, fromCar: false, lateBy: 25)
        #expect(try await h.place(20) == h.shop)
    }

    @Test("\"I'm at the taco shop\" while parked pins it at the car's fix, not the phone's")
    func teachesFromTheCar() async throws {
        let h = try await harness()
        defer { Task { await h.persistence.cluster.disconnect() } }
        let place = try EntityID(validating: "place:new-shop-\(UUID().uuidString.lowercased())")
        try await h.car(CarEvents.tripStarted, minutes: 0)
        try await h.fix(north: 3_000, minutes: 10, fromCar: true)
        try await h.car(CarEvents.parked, minutes: 10.5)
        try await h.fix(north: 3_060, minutes: 12, fromCar: false)
        try await h.send(
            try WorldEventEnvelope(
                type: GivenFactAnnouncement.eventType, occurredAt: h.at(13),
                source: EventSource(
                    id: try SourceID(validating: "mind:beaky"), kind: "mind",
                    sourceEventID: UUID().uuidString),
                subjectIDs: [h.april], epistemic: EpistemicState(type: .reported, confidence: 1),
                payload: [
                    "subject_id": .string(h.april.rawValue),
                    "predicate": .string(WorldFacts.presencePlace),
                    "value": .string(place.rawValue),
                ]))
        let pin = try #require(
            try await h.persistence.facts.currentFacts(subjectID: place, at: h.at(14))
                .first { $0.predicate == WorldFacts.placeGeo }
                .flatMap { PlacePin($0.value) })
        #expect(abs(pin.latitude - (h.latitude + 3_000 * meter)) < 1e-9)
        // Learned from a fix, it keeps the 75 m floor, however precise the car.
        #expect(pin.radius == 75)
    }
}
