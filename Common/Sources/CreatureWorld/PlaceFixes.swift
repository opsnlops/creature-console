import Foundation
import WorldCore

/// Whose fix says where April is (#310): the car's GPS is good to a few meters, her phone's is
/// often 30-60 m unsure. While the car is on, or was on recently, the car's says; once it has
/// been off a while - after a flight - the phone's does again. The choice is pure; the lookups
/// read the store at a moment, never by arrival order.
enum PlaceFixes {
    /// How long after the car's last fix it still says where she is: a meal or the gym after
    /// she parks. Longer, and the car has been off a while: the phone places her again.
    static let carTrusted: TimeInterval = 2 * 60 * 60
    /// How far a phone fix must be from the parked car, beyond both fixes' doubt, to count
    /// while the car is trusted: she walked off, or someone else drove her.
    static let walkedAway: Double = 150
    /// How close to `car.parked` the car's fix is its park fix: the car sends the two together.
    static let parkSlop: TimeInterval = 120
    /// A fix that arrives later than this after it was taken is history - a backlog sent when
    /// the car gets home. It is recorded with its true time, but places no one.
    static let staleAfter: TimeInterval = 15 * 60

    enum Source: Equatable, Sendable {
        case phone
        case car
    }

    /// The fix that says where she is at `moment`, and whose it is; nil when neither does.
    /// - The car's last fix is at most `carTrusted` old: the car's - unless the car is parked
    ///   and a newer phone fix is well away from it.
    /// - Otherwise the phone's, while it is fresh.
    static func choose(phone: PhoneFix?, car: PhoneFix?, driving: Bool, at moment: Date)
        -> (fix: PhoneFix, source: Source)?
    {
        let fresh = phone.flatMap {
            moment.timeIntervalSince($0.at) <= PlaceTeachingRule.freshness ? $0 : nil
        }
        if let car, moment.timeIntervalSince(car.at) <= carTrusted {
            if !driving, let fresh, fresh.at >= car.at, isAway(fresh, from: car) {
                return (fresh, .phone)
            }
            return (car, .car)
        }
        return fresh.map { ($0, .phone) }
    }

    /// Whether a phone fix is well away from where the car is, beyond what either may be off.
    static func isAway(_ phone: PhoneFix, from car: PhoneFix) -> Bool {
        PlacePin.distance(phone.latitude, phone.longitude, car.latitude, car.longitude)
            > phone.accuracy + car.accuracy + walkedAway
    }

    /// Whether an event arrived too late to be news about where she is. A car's may still be:
    /// see `stillParked`.
    static func isStale(_ event: WorldEventEnvelope) -> Bool {
        guard let received = event.receivedAt else { return false }
        return received.timeIntervalSince(event.occurredAt) > staleAfter
    }

    /// Whether a car's park, told late, is still true: the car lost its signal where it parked
    /// - a garage - and has sent no fix since, and is not driving. A drive's backlog, sent once
    /// it is home again, is history.
    static func stillParked(
        _ fix: Fact, of person: EntityID, told event: WorldEventEnvelope, in facts: FactRepository
    ) async throws -> Bool {
        let received = event.receivedAt ?? event.occurredAt
        guard
            let latest = try await facts.fact(of: person, WorldFacts.locationCarGPS, at: received),
            latest.factID == fix.factID
        else { return false }
        return try await !isDriving(fix.origin, at: received, in: facts)
    }

    // MARK: - The store

    /// The car's last fix on `person` by `moment`, the fact it is, and whether that car was
    /// driving then.
    static func car(of person: EntityID, at moment: Date, in facts: FactRepository)
        async throws -> (fix: PhoneFix, fact: Fact, driving: Bool)?
    {
        guard let fact = try await facts.fact(of: person, WorldFacts.locationCarGPS, at: moment),
            let fix = PhoneFix(fact)
        else { return nil }
        return (fix, fact, try await isDriving(fact.origin, at: moment, in: facts))
    }

    /// Whether the car that is `source` was driving at `moment`: its `car.driving` and its
    /// fixes share a source.
    static func isDriving(_ source: SourceID?, at moment: Date, in facts: FactRepository)
        async throws -> Bool
    {
        guard let source else { return false }
        for car in try await facts.subjects(withPredicate: WorldFacts.carDriving, at: moment) {
            if let driving = try await facts.fact(of: car, WorldFacts.carDriving, at: moment),
                driving.origin == source
            {
                return driving.value == .bool(true)
            }
        }
        return false
    }
}
