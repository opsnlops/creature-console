import Foundation
import WorldCore

/// What the house tells the world, as facts: doors, motion, people, measurements, and the
/// lighting scenes it offers and is set to. The adapter (`creature-house`) owns Home Assistant's
/// vocabulary; by the time an event is here it is already about a place or a person.
struct HouseReducer: WorldReducer {
    let eventTypes: Set<WorldEventType> = [
        HouseEvents.doorLocked, HouseEvents.doorUnlocked, HouseEvents.doorOpened,
        HouseEvents.doorClosed, HouseEvents.motionDetected, HouseEvents.motionCleared,
        HouseEvents.personSeen, HouseEvents.vehicleSeen, HouseEvents.animalSeen,
        HouseEvents.personGone, HouseEvents.vehicleGone,
        HouseEvents.cameraWatching,
        HouseEvents.personArrived, HouseEvents.personLeft, HouseEvents.personLocated,
        HouseEvents.measurementChanged, HouseEvents.mediaChanged,
        HouseEvents.scenesOffered, HouseEvents.sceneRequested, HouseEvents.sceneActivated,
    ]

    func reduce(_ event: WorldEventEnvelope) throws -> WorldReduction {
        guard let subject = event.subjectIDs.first else { return WorldReduction() }
        let producer = FactProducer(kind: PresenceFacts.producerKind, id: "house", version: "1")
        func fact(
            _ predicate: String, _ value: WorldJSONValue, validFor: TimeInterval? = nil,
            epistemic: EpistemicState? = nil
        ) throws -> Fact {
            try Fact(
                subjectID: subject,
                predicate: predicate,
                value: value,
                epistemic: try epistemic ?? EpistemicState(type: .observed, confidence: 1),
                validFrom: event.occurredAt,
                validTo: validFor.map { event.occurredAt.addingTimeInterval($0) },
                derivedFrom: [.event(event.eventID)],
                producer: producer
            )
        }
        switch event.type {
        case HouseEvents.doorLocked:
            return WorldReduction(changedFacts: [try fact(WorldFacts.doorLock, .string("locked"))])
        case HouseEvents.doorUnlocked:
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.doorLock, .string("unlocked"))
            ])
        case HouseEvents.doorOpened:
            return WorldReduction(changedFacts: [try fact(WorldFacts.doorState, .string("open"))])
        case HouseEvents.doorClosed:
            return WorldReduction(changedFacts: [try fact(WorldFacts.doorState, .string("closed"))])
        case HouseEvents.motionDetected:
            // Motion is a moment, not a state: it stops being news on its own.
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.motionActive, .bool(true), validFor: Self.motionLifetime)
            ])
        case HouseEvents.motionCleared:
            return WorldReduction(changedFacts: [try fact(WorldFacts.motionActive, .bool(false))])
        case HouseEvents.cameraWatching:
            return WorldReduction(changedFacts: [try fact(WorldFacts.cameraWatching, .bool(true))])
        case HouseEvents.personSeen, HouseEvents.vehicleSeen, HouseEvents.animalSeen:
            let what =
                switch event.type {
                case HouseEvents.personSeen: "person"
                case HouseEvents.vehicleSeen: "vehicle"
                default: "animal"
                }
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.seenPrefix + what, .bool(true), validFor: Self.motionLifetime)
            ])
        case HouseEvents.personGone, HouseEvents.vehicleGone:
            // The sighting is over: the seen.* fact goes, whatever life it had left.
            let what = event.type == HouseEvents.personGone ? "person" : "vehicle"
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.seenPrefix + what, .bool(false), validFor: 1)
            ])
        case HouseEvents.personLocated:
            // Where her phone is, for the world alone (#248). Half an hour: the house tells a
            // fix again every ten minutes, so an older one has lost the phone. A car's fix is
            // kept apart, and stands until its next: parked, it is still where the car is (#310).
            guard case .number(let latitude)? = event.payload["latitude"],
                case .number(let longitude)? = event.payload["longitude"]
            else { return WorldReduction() }
            var value: [String: WorldJSONValue] = [
                "latitude": .number(latitude), "longitude": .number(longitude),
            ]
            if case .number(let accuracy)? = event.payload["accuracy_m"] {
                value["accuracy_m"] = .number(accuracy)
            }
            if event.source.kind == CarEvents.sourceKind {
                // Its source ties it to the car's own `car.driving`.
                var fix = try fact(WorldFacts.locationCarGPS, .object(value))
                fix.origin = event.source.id
                return WorldReduction(changedFacts: [fix])
            }
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.locationGPS, .object(value), validFor: Self.fixLifetime)
            ])
        case HouseEvents.personArrived, HouseEvents.personLeft:
            // Evidence: this supersedes the configured assumption for the same person - and
            // whatever the minds had been told about where they were ("at the doctor" until
            // 7 AM, learned at 10), or the world guessed from her phone at a place she taught.
            // April: "I know better than they do where I am."
            let state: PersonPresenceState = event.type == HouseEvents.personArrived ? .home : .away
            return WorldReduction(
                changedFacts: [try fact(WorldFacts.personState, .string(state.rawValue))],
                retractions: [
                    FactRetraction(
                        subjectID: subject, predicatePrefix: WorldFacts.presencePrefix,
                        except: [WorldFacts.personState], producer: producer,
                        bases: [.reported, .inferred])
                ])
        case HouseEvents.measurementChanged:
            guard case .string(let predicate)? = event.payload["predicate"],
                let value = event.payload["value"]
            else { return WorldReduction() }
            // A measurement the world worked out - the daylight's trend - says how long it
            // holds and how it is known; the house's readings hold until the next.
            var lifetime: TimeInterval?
            if case .number(let seconds)? = event.payload["valid_for_seconds"], seconds > 0 {
                lifetime = seconds
            }
            return WorldReduction(changedFacts: [
                try fact(
                    WorldFacts.environmentPrefix + predicate, value, validFor: lifetime,
                    epistemic: event.epistemic)
            ])
        case HouseEvents.mediaChanged:
            // On: the words, until the next change. Off: gone - a `null` that ends the old
            // value and is gone itself a second later.
            guard case .string(let predicate)? = event.payload["predicate"] else {
                return WorldReduction()
            }
            let value = event.payload["value"] ?? .null
            return WorldReduction(changedFacts: [
                try fact(
                    WorldFacts.mediaPrefix + predicate, value,
                    validFor: value == .null ? 1 : nil)
            ])
        case HouseEvents.scenesOffered:
            guard let scenes = event.payload["scenes"] else { return WorldReduction() }
            return WorldReduction(changedFacts: [try fact(WorldFacts.houseScenes, scenes)])
        case HouseEvents.sceneRequested:
            guard let scene = event.payload["scene"] else { return WorldReduction() }
            return WorldReduction(changedFacts: [
                try fact(WorldFacts.houseSceneRequested, scene, validFor: Self.requestLifetime)
            ])
        case HouseEvents.sceneActivated:
            guard let scene = event.payload["scene"] else { return WorldReduction() }
            return WorldReduction(changedFacts: [try fact(WorldFacts.houseScene, scene)])
        default:
            return WorldReduction()
        }
    }

    static let motionLifetime: TimeInterval = 10 * 60
    /// How long a phone's fix stands (#248).
    static let fixLifetime: TimeInterval = 30 * 60
    static let requestLifetime: TimeInterval = 120
}

/// Whether a car is driving (#310): `car.driving` on its id, true from `car.trip_started` and
/// false from `car.parked`. The world reads it to know whose fix says where April is.
struct CarReducer: WorldReducer {
    let eventTypes: Set<WorldEventType> = [CarEvents.tripStarted, CarEvents.parked]

    func reduce(_ event: WorldEventEnvelope) throws -> WorldReduction {
        guard let car = event.subjectIDs.first else { return WorldReduction() }
        return WorldReduction(changedFacts: [
            try Fact(
                subjectID: car, predicate: WorldFacts.carDriving,
                value: .bool(event.type == CarEvents.tripStarted),
                epistemic: try EpistemicState(type: .observed, confidence: 1),
                validFrom: event.occurredAt, derivedFrom: [.event(event.eventID)],
                producer: FactProducer(kind: "reducer", id: "car", version: "1"),
                origin: event.source.id)
        ])
    }
}
