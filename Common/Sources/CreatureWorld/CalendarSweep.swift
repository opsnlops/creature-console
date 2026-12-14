import Foundation
import WorldCore

/// One view of the calendar for both minute rules. A long-running visit can
/// have started days ago. Its end, including the grace period, decides expiry.
struct CalendarSweep: Sendable {
    struct Entry: Sendable {
        let id: EntityID
        let start: Date
        let visitorUntil: Date?
        let considerDeparture: Bool
    }

    let now: Date
    let entries: [Entry]
    let details: [EntityID: [Fact]]

    static func load(facts: FactRepository, now: Date, departures: DepartureRuleConfiguration)
        async throws -> Self
    {
        let starts = try await facts.currentFacts(
            about: [], predicate: WorldFacts.calendarStartsAt, limit: 500, at: now)
        let visitorHorizon = now.addingTimeInterval(VisitorRule.horizon)
        let departureHorizon = now.addingTimeInterval(TimeInterval(departures.horizonHours) * 3_600)
        let upcoming = starts.compactMap { fact -> (EntityID, Date)? in
            guard case .string(let raw) = fact.value, let start = WorldJSON.date(from: raw),
                start <= max(visitorHorizon, departureHorizon)
            else { return nil }
            return (fact.subjectID, start)
        }
        let ends = try await facts.ruleParts(
            about: upcoming.map(\.0), predicates: ["calendar.ends_at"], at: now)
        let entries = upcoming.compactMap { id, start -> Entry? in
            let departure = start > now && start <= departureHorizon
            let end = ends[id]?.text("calendar.ends_at").flatMap(WorldJSON.date(from:)) ?? start
            let until = end.addingTimeInterval(VisitorRule.lingerAfterEnd)
            let visitor = start <= visitorHorizon && until > now
            guard visitor || departure else { return nil }
            return Entry(
                id: id, start: start, visitorUntil: visitor ? until : nil,
                considerDeparture: departure)
        }
        let details = try await facts.ruleParts(
            about: entries.map(\.id),
            predicates: [
                "calendar.with", "calendar.location", "calendar.when",
                WorldFacts.calendarTitle, "calendar.all_day",
            ], at: now)
        return Self(now: now, entries: entries, details: details)
    }

    static func isAtHome(_ location: String?, matching words: [String]) -> Bool {
        guard let lower = location?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !lower.isEmpty
        else { return true }
        return words.contains { lower.contains($0) }
    }
}
