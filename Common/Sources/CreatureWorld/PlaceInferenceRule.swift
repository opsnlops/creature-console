import Foundation
import WorldCore

/// Where April is, without being told (#248, slice 3): on each fix that says where she is - the
/// car's while it is on or was recently, her phone's otherwise (#310) - the nearest
/// taught place whose circle reaches her - MongoDB's `$geoNear` over the pins - becomes
/// `presence.place` on her, inferred. A fix outside the place she is at ends it. A still phone
/// sends nothing (seen 2026-10-22: 39 minutes at the dentist, 70 at the gym), so a place lasts
/// until a fix elsewhere or until she is home, never by its age. The birds are told the place,
/// never the point.
actor PlaceInferenceRule {
    /// How sure the world is with her at a place's pin, and at the edge of its reach.
    static let sureAtPin = 0.95
    static let sureAtEdge = 0.7

    private let facts: FactRepository
    private let accept: @Sendable (WorldEventEnvelope) async throws -> Void

    init(
        facts: FactRepository, accept: @escaping @Sendable (WorldEventEnvelope) async throws -> Void
    ) {
        self.facts = facts
        self.accept = accept
    }

    /// How sure the world is that she is at a place `meters` from its pin, the place and her fix
    /// together reaching `reach`.
    static func confidence(meters: Double, reach: Double) -> Double {
        let way = reach > 0 ? min(max(meters / reach, 0), 1) : 0
        return sureAtPin - (sureAtPin - sureAtEdge) * way
    }

    /// An event from the world's stream: a fix, from the phone or the car, or the car parking.
    /// Anything else is ignored, and so is a fix that arrived too late to be news - unless it is
    /// the car's park, and the car is still there (#310).
    func heard(_ event: WorldEventEnvelope) async throws {
        if event.type == CarEvents.parked {
            try await parked(event)
            return
        }
        guard event.type == HouseEvents.personLocated, let person = event.subjectIDs.first,
            case .number(let latitude)? = event.payload["latitude"],
            case .number(let longitude)? = event.payload["longitude"],
            case .number(let accuracy)? = event.payload["accuracy_m"],
            accuracy <= PlaceTeachingRule.vaguest
        else { return }
        let now = event.occurredAt
        let fix = PhoneFix(latitude: latitude, longitude: longitude, accuracy: accuracy, at: now)
        let late = PlaceFixes.isStale(event)
        if event.source.kind == CarEvents.sourceKind {
            // Driving past a place is not arriving at it: while the car drives, its fix can only
            // say she has left. The fix it sends as it parks - up to `parkSlop` before - places
            // her.
            let driving = try await PlaceFixes.isDriving(
                event.source.id, at: now.addingTimeInterval(PlaceFixes.parkSlop), in: facts)
            if late {
                guard !driving,
                    let held = try await facts.fact(
                        of: person, WorldFacts.locationCarGPS, at: now),
                    held.validFrom == now,
                    try await PlaceFixes.stillParked(held, of: person, told: event, in: facts)
                else { return }
            }
            try await place(person, at: fix, from: event, arriving: !driving)
            return
        }
        guard !late else { return }
        // The phone's fix, unless the car's says where she is.
        let car = try await PlaceFixes.car(of: person, at: now, in: facts)
        guard
            PlaceFixes.choose(
                phone: fix, car: car?.fix, driving: car?.driving ?? false, at: now)?.source
                == .phone
        else { return }
        try await place(person, at: fix, from: event, arriving: true)
    }

    /// The car parked: its fix from then places her, whichever of the two arrived first.
    private func parked(_ event: WorldEventEnvelope) async throws {
        let parkedAt = event.occurredAt
        let latest = parkedAt.addingTimeInterval(PlaceFixes.parkSlop)
        let held = try await facts.currentFacts(
            about: [], predicate: WorldFacts.locationCarGPS, limit: 100, at: latest)
        for person in Set(held.filter { $0.origin == event.source.id }.map(\.subjectID)) {
            guard
                let fact = try await facts.fact(of: person, WorldFacts.locationCarGPS, at: latest),
                fact.origin == event.source.id, let fix = PhoneFix(fact),
                abs(fix.at.timeIntervalSince(parkedAt)) <= PlaceFixes.parkSlop,
                fix.accuracy <= PlaceTeachingRule.vaguest
            else { continue }
            if PlaceFixes.isStale(event) {
                guard try await PlaceFixes.stillParked(fact, of: person, told: event, in: facts)
                else { continue }
            }
            try await place(person, at: fix, from: event, arriving: true)
        }
    }

    /// Where `fix` puts `person`: at the nearest place whose circle reaches it, when she may
    /// be `arriving`; out of the place she is at, when it no longer reaches her.
    private func place(
        _ person: EntityID, at fix: PhoneFix, from event: WorldEventEnvelope, arriving: Bool
    ) async throws {
        let now = fix.at
        let current = try await facts.currentFacts(subjectID: person, at: now)
        // At the house the house knows, and arriving there ends every place.
        let home = WorldJSONValue.string(PersonPresenceState.home.rawValue)
        if current.contains(where: { $0.predicate == WorldFacts.personState && $0.value == home }) {
            return
        }
        let here = current.first { $0.predicate == WorldFacts.presencePlace }
        let at = here.flatMap { WorldFacts.link(in: $0.value) }

        let near = try await facts.placesNear(
            latitude: fix.latitude, longitude: fix.longitude, slack: fix.accuracy, at: now)
        if arriving, let (pin, meters) = near.first {
            // Already there, by her word or the world's: when she arrived stays as it was.
            guard pin.subjectID != at else { return }
            let reach = (PlacePin(pin.value)?.radius ?? 0) + fix.accuracy
            try await cast(
                .string(pin.subjectID.rawValue), on: person, from: event, at: now,
                epistemic: EpistemicState(
                    type: .inferred, confidence: Self.confidence(meters: meters, reach: reach)),
                causedBy: [.event(event.eventID), .fact(pin.factID)], key: "at")
            return
        }
        // Still within the reach of the place she is at.
        if near.contains(where: { $0.fact.subjectID == at }) { return }
        // Out of every place's reach. If she is at a place with a pin, she has left it; one told
        // without a fix to pin it cannot be judged by a point, and keeps its own end.
        guard let here, let at,
            let pin = try await facts.currentFacts(subjectID: at, at: now)
                .first(where: { $0.predicate == WorldFacts.placeGeo })
        else { return }
        try await cast(
            .null, on: person, from: event, at: now,
            epistemic: EpistemicState(type: .inferred, confidence: 1),
            causedBy: [.event(event.eventID), .fact(here.factID), .fact(pin.factID)], key: "left",
            validFor: 1)
    }

    private func cast(
        _ value: WorldJSONValue, on person: EntityID, from fix: WorldEventEnvelope, at: Date,
        epistemic: EpistemicState, causedBy: [ProvenanceReference], key: String,
        validFor seconds: Double? = nil
    ) async throws {
        var payload: [String: WorldJSONValue] = [
            "subject_id": .string(person.rawValue),
            "predicate": .string(WorldFacts.presencePlace),
            "value": value,
        ]
        if let seconds { payload["valid_for_seconds"] = .number(seconds) }
        try await accept(
            try WorldEventEnvelope(
                type: GivenFactAnnouncement.eventType,
                occurredAt: at,
                source: EventSource(
                    id: PlaceTeachingRule.sourceID, kind: "world",
                    // One answer per fix: a replayed event changes nothing.
                    sourceEventID: "\(key):\(fix.eventID.rawValue)"),
                subjectIDs: [person],
                epistemic: epistemic,
                payload: payload,
                causedBy: causedBy,
                trace: fix.trace))
    }
}
