import Foundation
import Testing
import WorldCore

@testable import Information_Bridge

@Suite("The calendar, as facts")
struct CalendarTests {
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!
    private let jesse = try! EntityID(validating: "person:jesse")
    // 2026-09-17 14:00 PDT
    private let thursday = Date(timeIntervalSince1970: 1_789_678_800)

    private var resolver: PersonResolver {
        PersonResolver(
            cards: [
                ContactCard(
                    identifier: "card-jesse", givenName: "Jesse", familyName: "Alvarez",
                    nickname: "", organization: "", jobTitle: "", phones: [:],
                    emails: ["work": "jesse@example.com"], addresses: [:], birthday: nil,
                    relations: [:])
            ],
            map: ["card-jesse": ContactMapping(entityID: jesse)])
    }

    private func item(
        _ title: String, attendees: [CalendarItem.Attendee] = [], location: String = "",
        allDay: Bool = false
    ) -> CalendarItem {
        CalendarItem(
            identifier: "ABC-123:2026-09-17T21:00:00Z", calendar: "Home", title: title,
            location: location, notes: "private notes never leave", starts: thursday,
            ends: thursday.addingTimeInterval(7_200), isAllDay: allDay, attendees: attendees)
    }

    @Test(
        "A ghost the world still holds - cast by another Mac's Bridge - is taken back; outside the window it is left alone"
    )
    func ghostsAreRetracted() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("calendar-ghosts-\(UUID().uuidString)")
        let casts = Casts()
        let now = thursday.addingTimeInterval(-86_400)
        func held(_ entity: String, starts: Date) throws -> [Fact] {
            try ["calendar.title", "calendar.starts_at"].map { predicate in
                try Fact(
                    subjectID: EntityID(validating: entity), predicate: predicate,
                    value: .string(
                        predicate == "calendar.starts_at" ? WorldJSON.timestamp(starts) : "Ghost"),
                    epistemic: EpistemicState(type: .reported, confidence: 1), validFrom: now,
                    derivedFrom: [],
                    producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
            }
        }
        // The world holds: the event the calendar still has, a deleted one from last week
        // (cast on cottontail; this ledger never knew it), and one two years out.
        let wanted = item("Deck")
        let worldFacts =
            try held(CalendarFacts.entityID(for: wanted).rawValue, starts: thursday)
            + held("event:deleted-20260911", starts: now.addingTimeInterval(-6 * 86_400))
            + held("event:faraway-20280101", starts: now.addingTimeInterval(500 * 86_400))
        let mirror = WorldMirror { prefix in worldFacts.filter { $0.predicate.hasPrefix(prefix) } }
        let source = CalendarSource(
            directory: directory, zone: pacific, allowed: nil,
            read: { _, _, _ in [wanted] }, resolver: { resolver }, mirror: mirror
        ) { await casts.note($0) }
        await source.poll(now: now)
        let events = await casts.events
        let retracted = events.filter { $0.payload["value"] == .null }
        #expect(
            Set(retracted.map { $0.payload["subject_id"] }) == [.string("event:deleted-20260911")])
        #expect(retracted.count == 2)
        #expect(
            retracted.allSatisfy {
                $0.source.sourceEventID?.hasPrefix("ghost:event:deleted-20260911") == true
            })
        #expect(!events.contains { $0.payload["subject_id"] == .string("event:faraway-20280101") })
        // And the other way: the world lacks the event this ledger remembers casting - it was
        // taken down behind the ledger's back - so it is cast again.
        let emptied = WorldMirror { _ in [] }
        let healing = CalendarSource(
            directory: directory, zone: pacific, allowed: nil,
            read: { _, _, _ in [wanted] }, resolver: { resolver }, mirror: emptied
        ) { await casts.note($0) }
        let before = await casts.events.count
        await healing.poll(now: now.addingTimeInterval(60))
        let recast = await casts.events.dropFirst(before)
        #expect(recast.count == 5)
        #expect(
            recast.allSatisfy {
                $0.payload["subject_id"] == .string(CalendarFacts.entityID(for: wanted).rawValue)
                    && $0.payload["value"] != .null
            })
        // Once the world has them, nothing more.
        let whole = WorldMirror { prefix in
            try [
                "calendar.title", "calendar.when", "calendar.starts_at", "calendar.ends_at",
                "calendar.calendar",
            ]
            .map { predicate in
                try Fact(
                    subjectID: CalendarFacts.entityID(for: wanted), predicate: predicate,
                    value: .string("x"), epistemic: EpistemicState(type: .reported, confidence: 1),
                    validFrom: now, derivedFrom: [],
                    producer: FactProducer(kind: "reducer", id: "given-facts", version: "1"))
            }.filter { $0.predicate.hasPrefix(prefix) }
        }
        let settled = CalendarSource(
            directory: directory, zone: pacific, allowed: nil,
            read: { _, _, _ in [wanted] }, resolver: { resolver }, mirror: whole
        ) { await casts.note($0) }
        let quiet = await casts.events.count
        await settled.poll(now: now.addingTimeInterval(120))
        #expect(await casts.events.count == quiet)
        // A read that finds nothing takes nothing back: the world is not wrong because this
        // Mac cannot see.
        let blind = Casts()
        let blindSource = CalendarSource(
            directory: directory.appendingPathComponent("blind"), zone: pacific, allowed: nil,
            read: { _, _, _ in [] }, resolver: { resolver }, mirror: mirror
        ) { await blind.note($0) }
        await blindSource.poll(now: now)
        #expect(await blind.events.isEmpty)
        // The wanted event was cast, never retracted.
        #expect(
            !events.contains {
                $0.payload["subject_id"] == .string(CalendarFacts.entityID(for: wanted).rawValue)
                    && $0.payload["value"] == .null
            })
    }

    @Test("An event becomes facts in human words, with the person found by attendee or title")
    func eventBecomesFacts() {
        let byAttendee = CalendarFacts.facts(
            from: item(
                "Deck boards", attendees: [.init(name: "J. Alvarez", email: "jesse@example.com")],
                location: "Home"),
            resolver: resolver, zone: pacific, now: thursday)
        #expect(byAttendee.entityID.rawValue == "event:abc-123-20260917")
        #expect(byAttendee.facts["calendar.title"] == .string("Deck boards"))
        #expect(byAttendee.facts["calendar.when"] == .string("Thursday, September 17 at 2:00 PM"))
        #expect(byAttendee.facts["calendar.with"] == .string("person:jesse"))
        #expect(byAttendee.facts["calendar.location"] == .string("Home"))
        #expect(byAttendee.facts["calendar.starts_at"] == .string("2026-09-17T21:00:00.000Z"))
        #expect(byAttendee.facts["calendar.all_day"] == nil)
        #expect(byAttendee.facts.values.contains(.string("private notes never leave")) == false)
        // Held for 90 days after it ends, so "when was Jesse last here?" has an answer.
        #expect(byAttendee.validUntil == thursday.addingTimeInterval(7_200 + 90 * 86_400))

        let byTitle = CalendarFacts.facts(
            from: item("Jesse - deck boards 2pm"), resolver: resolver, zone: pacific, now: thursday)
        #expect(byTitle.facts["calendar.with"] == .string("person:jesse"))

        let nobody = CalendarFacts.facts(
            from: item("Dentist", allDay: true), resolver: resolver, zone: pacific, now: thursday)
        #expect(nobody.facts["calendar.with"] == nil)

        // April's own word in the notes beats the guess, either way.
        var told = item("Dentist")
        told.notes = "bring the forms\nBeaky: person:jesse"
        #expect(
            CalendarFacts.facts(from: told, resolver: resolver, zone: pacific, now: thursday)
                .facts["calendar.with"] == .string("person:jesse"))
        var notJesse = item("Jesse - deck boards")
        notJesse.notes = "beaky: nobody"
        #expect(
            CalendarFacts.facts(from: notJesse, resolver: resolver, zone: pacific, now: thursday)
                .facts["calendar.with"] == nil)
        #expect(nobody.facts["calendar.when"] == .string("Thursday, September 17 (all day)"))
        #expect(nobody.facts["calendar.all_day"] == .bool(true))
        #expect(CalendarFacts.worldOnly == ["calendar.starts_at", "calendar.ends_at"])
    }

    @Test("A cancelled event is taken back; a rescheduled one re-cast")
    func cancelledAndRescheduled() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "calendar-tests-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let casts = Casts()
        let book = Agenda(items: [item("Deck boards", location: "Home")])
        let resolver = self.resolver
        let source = CalendarSource(
            directory: directory, zone: pacific, allowed: nil,
            read: { _, _, _ in await book.items }, resolver: { resolver }
        ) { await casts.note($0) }
        await source.poll(now: thursday.addingTimeInterval(-86_400))
        let first = await casts.events.count
        #expect(first == 6)
        #expect(
            await casts.events.allSatisfy {
                $0.subjectIDs.first?.rawValue == "event:abc-123-20260917"
            })
        #expect(await casts.events.allSatisfy { $0.payload["valid_to"] != nil })

        var later = item("Deck boards", location: "Home")
        later.starts = thursday.addingTimeInterval(3_600)
        later.ends = later.starts.addingTimeInterval(7_200)
        await book.replace([later])
        await source.poll(now: thursday.addingTimeInterval(-80_000))
        let changed = await casts.events.dropFirst(first)
        #expect(
            Set(
                changed.compactMap {
                    if case .string(let p)? = $0.payload["predicate"] { p } else { nil }
                })
                == ["calendar.when", "calendar.starts_at", "calendar.ends_at"])

        await book.replace([])
        await source.poll(now: thursday.addingTimeInterval(-70_000))
        let gone = await casts.events.dropFirst(first + changed.count)
        #expect(gone.count == 6)
        #expect(gone.allSatisfy { $0.payload["value"] == .null })
    }
}

private actor Casts {
    private(set) var events: [WorldEventEnvelope] = []
    func note(_ event: WorldEventEnvelope) { events.append(event) }
}

private actor Agenda {
    private(set) var items: [CalendarItem]
    init(items: [CalendarItem]) { self.items = items }
    func replace(_ items: [CalendarItem]) { self.items = items }
}

@Suite("A date in another year says so")
struct CalendarYearTests {
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!
    // 2026-09-22 12:00 PDT.
    private let now = Date(timeIntervalSince1970: 1_790_103_600)

    private func item(starts: Date, allDay: Bool = false) -> CalendarItem {
        CalendarItem(
            identifier: "event:training", calendar: "Home", title: "Personal Training",
            location: "Freeland", notes: "", starts: starts,
            ends: starts.addingTimeInterval(3_600), isAllDay: allDay, attendees: [])
    }

    @Test("This year is bare; another year names itself - a recurring event runs into next year")
    func namesTheYearWhenItIsNotThisOne() {
        // Tomorrow, this year.
        let tomorrow = item(starts: now.addingTimeInterval(28 * 3_600))
        #expect(
            CalendarFacts.when(tomorrow, zone: pacific, now: now)
                == "Wednesday, September 23 at 4:00 PM")
        // The same weekday a year on: the instance that left Beaky unable to tell it from
        // tomorrow (#206).
        let nextYear = item(starts: now.addingTimeInterval(364 * 86_400))
        #expect(CalendarFacts.when(nextYear, zone: pacific, now: now).contains("2027"))
        let allDay = item(starts: now.addingTimeInterval(364 * 86_400), allDay: true)
        #expect(CalendarFacts.when(allDay, zone: pacific, now: now).hasSuffix("2027 (all day)"))
        // A reminder, the same rule.
        #expect(
            !ReminderFacts.when(
                now.addingTimeInterval(3 * 86_400), hasTime: true, zone: pacific, now: now
            ).contains("202"))
        #expect(
            ReminderFacts.when(
                now.addingTimeInterval(400 * 86_400), hasTime: false, zone: pacific, now: now
            ).contains("2027"))
    }
}
