import Foundation

/// The world's current facts about some subjects, for a percept. Bounded so a mind's prompt
/// stays a window, never a dump.
public protocol WorldKnowledgeProviding: Sendable {
    /// Facts about `subjects`, and about anyone the world knows who is named in `text` — so a
    /// question about Polly carries what the world knows of Polly. The first `character:` among
    /// the subjects is the mind being handed them, and the memories that ride along are its own.
    func currentFacts(about subjects: [EntityID], mentionedIn text: String?, limit: Int)
        async throws -> [Fact]

    /// The same facts in two parts (#245): the standing page, what `subjects` alone bring, and
    /// what the words called up beside it. A mind caches the standing part all day and sends
    /// what the words brought fresh.
    func page(about subjects: [EntityID], mentionedIn text: String?, limit: Int)
        async throws -> KnowledgePage

    /// What just happened around `subjects`: the recent events for them, oldest first. Facts
    /// are the present; the happenings are the story, and the story is where a mind works out
    /// that the door unlocking and then a person at the carport was April going out.
    func recentHappenings(about subjects: [EntityID], since: Date, limit: Int)
        async throws -> [Happening]

    /// The last things `characterID` said aloud, newest last, across scenes.
    func recentLines(of characterID: EntityID, limit: Int) async throws -> [SpokenLine]

    /// What the given predicates mean, for the glossary a mind is handed beside the facts.
    func meanings(of predicates: Set<String>) async throws -> [String: String]
}

extension WorldKnowledgeProviding {
    public func currentFacts(about subjects: [EntityID], limit: Int) async throws -> [Fact] {
        try await currentFacts(about: subjects, mentionedIn: nil, limit: limit)
    }

    /// The standing page is the page with no words, exactly: anything else would change with
    /// every scene and could never be read back. What the words call up is the page with them,
    /// less the standing page, so a name never pushes a standing fact off - Jesse's facts once
    /// took ten of Beaky's thirty. The two are gathered at once.
    public func page(about subjects: [EntityID], mentionedIn text: String?, limit: Int)
        async throws -> KnowledgePage
    {
        guard let text, !text.isEmpty else {
            return KnowledgePage(
                facts: try await currentFacts(about: subjects, mentionedIn: nil, limit: limit),
                calledUp: [])
        }
        async let standing = currentFacts(about: subjects, mentionedIn: nil, limit: limit)
        async let worded = currentFacts(about: subjects, mentionedIn: text, limit: limit)
        let kept = try await standing
        let held = Set(kept.map(\.factID))
        var brought: [Fact] = []
        var seen = held
        for fact in try await worded where seen.insert(fact.factID).inserted {
            brought.append(fact)
        }
        return KnowledgePage(facts: kept + brought, calledUp: brought.map(\.factID))
    }

    /// Without a record of speech, nothing said lately.
    public func recentLines(of characterID: EntityID, limit: Int) async throws -> [SpokenLine] {
        []
    }

    public func recentHappenings(about subjects: [EntityID], since: Date, limit: Int)
        async throws -> [Happening]
    {
        []
    }

    /// Without a store, the world's own catalogue.
    public func meanings(of predicates: Set<String>) async throws -> [String: String] {
        var meanings = WorldFacts.meanings.filter { predicates.contains($0.key) }
        for predicate in predicates where meanings[predicate] == nil {
            if let family = WorldFacts.memoryFamily(of: predicate) {
                meanings[predicate] = WorldFacts.meanings[family]
            }
        }
        return meanings
    }
}

/// A mind's facts for a moment (#245): the standing page first, then what the words called up,
/// whose ids are in `calledUp`.
public struct KnowledgePage: Hashable, Sendable {
    public var facts: [Fact]
    public var calledUp: [FactID]

    public init(facts: [Fact], calledUp: [FactID]) {
        self.facts = facts
        self.calledUp = calledUp
    }
}

/// A line a character spoke, as the world recorded it: for the mind's own "what I said
/// lately", so a bird never says the same thing twice in other words - the plan's
/// autobiographical memory at its smallest (§4.10: "Character actions must feed back... This
/// prevents repetition"). Kenny once said the same line in two scenes a minute apart: the
/// second opened before `scene.last` had the first.
public struct SpokenLine: Codable, Hashable, Sendable {
    public var at: Date
    public var text: String

    public init(at: Date, text: String) {
        self.at = at
        self.text = text
    }
}

/// One thing that happened, as a mind is told it: when, what kind, to whom or where, and the
/// world's own sentence for it when it has one. Never the payload.
public struct Happening: Codable, Hashable, Sendable {
    public var occurredAt: Date
    public var type: WorldEventType
    public var subjectID: EntityID
    public var summary: String?

    public init(occurredAt: Date, type: WorldEventType, subjectID: EntityID, summary: String? = nil)
    {
        self.occurredAt = occurredAt
        self.type = type
        self.subjectID = subjectID
        self.summary = summary
    }

    /// The kinds of event worth telling a mind about. Heartbeats, timers, pieces of lines, and
    /// measurements (state, already in the facts) are not a story.
    public static func isStoryworthy(_ type: WorldEventType) -> Bool {
        let raw = type.rawValue
        if raw == "camera.watching" || raw == "environment.measurement_changed"
            || WorldKnowledgeLimits.worldOnlyEventTypes.contains(type)
        {
            return false
        }
        return [
            "door.", "camera.", "motion.", "person.", "house.", "facts.", "departure.", "reminder.",
            "daylight.",
        ]
        .contains { raw.hasPrefix($0) }
    }

    /// Whether this event is a story, kind and source together: telemetry is not. A bird's
    /// power rail, read every thirty seconds, is a fact about its body and never a happening
    /// - thirty of them in a row pushed the door and the driveway out of the story entirely.
    public static func isStoryworthy(_ event: WorldEventEnvelope) -> Bool {
        guard isStoryworthy(event.type) else { return false }
        return !telemetrySourceKinds.contains(event.source.kind)
    }

    /// Sources whose facts are state, not story.
    public static let telemetrySourceKinds: Set<String> = ["body"]

    private enum CodingKeys: String, CodingKey {
        case occurredAt = "occurred_at"
        case type
        case subjectID = "subject_id"
        case summary
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        occurredAt = try container.decode(Date.self, forKey: .occurredAt)
        type = try container.decode(WorldEventType.self, forKey: .type)
        subjectID = try EntityID(validating: container.decode(String.self, forKey: .subjectID))
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(occurredAt, forKey: .occurredAt)
        try container.encode(type, forKey: .type)
        try container.encode(subjectID.rawValue, forKey: .subjectID)
        try container.encodeIfPresent(summary, forKey: .summary)
    }
}

/// The world before facts: nothing is known.
public struct NoWorldKnowledge: WorldKnowledgeProviding {
    public init() {}
    public func currentFacts(about subjects: [EntityID], mentionedIn text: String?, limit: Int)
        async throws -> [Fact]
    {
        []
    }
}

public enum WorldMentions {
    /// Something the world can describe: a person, and what they are to April when the world
    /// knows; or a thing, by the words that name it ("Servo Kit ×4" for an order).
    public struct Known: Equatable, Sendable {
        public var entityID: EntityID
        public var relationship: String?
        public var words: [String]

        public init(entityID: EntityID, relationship: String? = nil, words: [String] = []) {
            self.entityID = entityID
            self.relationship = relationship
            self.words = words
        }
    }

    /// The entities among `known` whose plain name ("polly" in `person:polly`) appears as a
    /// word in `text`, case-insensitively.
    public static func mentioned(in text: String, among known: [EntityID]) -> [EntityID] {
        mentioned(in: text, among: known.map { Known(entityID: $0) })
    }

    /// By name, or by what they are to April: "my mom" finds the person whose relationship is
    /// "Mother". The words of the relationship count, and their everyday synonyms.
    public static func mentioned(in text: String, among known: [Known]) -> [EntityID] {
        let words = Set(
            text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return known.filter { person in
            let raw = person.entityID.rawValue
            guard let colon = raw.firstIndex(of: ":") else { return false }
            if words.contains(String(raw[raw.index(after: colon)...]).lowercased()) {
                return true
            }
            // A thing named by its words - exactly, or their plural: "did I order a servo?"
            // finds the Servo Kit; "the kitchen light" does not.
            let named = person.words.flatMap {
                $0.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            }
            if named.contains(where: { name in
                name.count >= 3 && !Self.stopWords.contains(name)
                    && (words.contains(name) || words.contains(name + "s")
                        || words.contains(name + "es"))
            }) {
                return true
            }
            guard let relationship = person.relationship?.lowercased() else { return false }
            let relationWords = relationship.split(whereSeparator: { !$0.isLetter }).map(
                String.init)
            return relationWords.contains { word in
                words.contains(word) || (synonyms[word] ?? []).contains { words.contains($0) }
            }
        }
        .map(\.entityID)
    }

    /// Words in an item's name that name nothing: "Kit for the Pi" is found by "kit", not "for".
    static let stopWords: Set<String> = [
        "the", "and", "for", "with", "pack", "set", "new", "black", "white", "pcs", "piece",
        "pieces", "inch", "inches", "usb",
    ]

    /// The everyday words for a relationship: April says "mom", the card says "Mother".
    static let synonyms: [String: [String]] = [
        "mother": ["mom", "mum", "mama", "mommy"],
        "father": ["dad", "papa", "daddy"],
        "sister": ["sis"],
        "brother": ["bro"],
        "grandmother": ["grandma", "nana", "gran"],
        "grandfather": ["grandpa", "gramps"],
        "spouse": ["wife", "husband", "partner"],
        "contractor": ["builder"],
        "doctor": ["physician"],
    ]
}

public enum WorldKnowledgeLimits {
    /// The most facts a single percept carries.
    /// Trimmed by the numbers on 2026-09-17: "what time is it" cost 8.7k input tokens, 4.5k of
    /// them the moment. The envelope is the likely, not the possible; the tools have the rest.
    public static let maximumFacts = 30
    /// The most of a page's moment beside the thirty: what is observed, scheduled, or inferred
    /// right now. The thirty are what the world was told, which the minds cache all day; the
    /// moment comes and goes in minutes, and drawn together, a camera sighting pushed the
    /// oldest told fact off and every bird rewrote its cache (#251). On 2026-10-18 a bird's own
    /// subjects never had more than ten.
    public static let maximumMomentFacts = 15
    /// Families folded into one entry per subject and carried beside the thirty, never in
    /// them: on 2026-10-16 seven sensor readings and six forecasts took thirteen of Beaky's
    /// thirty, and one was something April had told her (#231).
    public static let foldedPrefixes = [WorldFacts.environmentPrefix, WorldFacts.forecastPrefix]
    /// What the stage is built from - who is in the room - carried beside the thirty: the agent
    /// writes "Here now: Beaky, Mango (he/him)" from it, never a line per fact.
    public static let stagePredicates: Set<String> = [
        WorldFacts.characterRegion, WorldFacts.pronouns,
    ]
    /// Kinds that are the world's alone by their nature, whatever the glossary says: a merged
    /// id's `entity.same_as` is bookkeeping, never something a mind is told (#229).
    /// Where a phone is, too, and where a taught place is: a bird is told a place, never a
    /// point (#248).
    public static let worldOnlyPredicates: Set<String> = [
        WorldFacts.entitySameAs, WorldFacts.locationGPS, WorldFacts.placeGeo,
        WorldFacts.locationCarGPS, WorldFacts.carDriving,
    ]
    /// Events whose payload is the world's alone: a mind never sees them, not in its story
    /// and not in its timeline (#248).
    public static let worldOnlyEventTypes: Set<WorldEventType> = [HouseEvents.personLocated]
    /// Events that are what a mind was handed - its window on the conversation, its whole page,
    /// its own memories - never a happening (#261). Another bird's is never a mind's to read:
    /// as Mango, `query_entity person:april` returned 35 of Beaky's and Caroll's, with their
    /// private memories and April's whispers to Beaky. What was said is `query_conversation`'s.
    public static let perceptEventTypes: Set<WorldEventType> = [
        PersonUtterancePercept.eventType, SceneTurnOffer.eventType,
    ]
    /// The most readings folded for one page: every sensor and forecast of the room's places,
    /// with room to spare - each subject's readings become one entry, whatever their number.
    public static let maximumFoldedReadings = 200
    /// Kinds that ride only when the words ask for them: a bird's body is a fact about a bird,
    /// and thirty telemetry lines are not what a clock question needs.
    public static let onRequestPrefixes: [String: Set<String>] = [
        "body.": [
            "body", "board", "temperature", "temp", "hot", "warm", "power", "volt", "volts",
            "amps", "watts", "motor", "motors", "servo", "servos", "sensor", "sensors", "battery",
            "feet", "foot", "wing", "wings", "beak", "load", "idle", "moving", "health",
        ]
    ]

    /// How far back the story a percept carries reaches, and how many happenings at most.
    public static let happeningsWindow: TimeInterval = 15 * 60
    public static let maximumHappenings = 12
    /// The most of a bird's own recent lines a percept carries - what it said lately, across
    /// scenes, so it does not say it again.
    public static let maximumRecentLines = 8
    /// The calendar rides along: this many upcoming events at most, soonest first.
    public static let maximumUpcomingEvents = 8
    /// And the day's reminders: this many at most. Only the day's - April: "we should only
    /// send her that day's reminders, to save on tokens" - the week's when the words are
    /// about time; the rest are for the tools.
    public static let maximumReminders = 6
    /// Words that make a question about time, widening the calendar window to a fortnight.
    /// Words that make the newest orders relevant even when nothing in them is named: "did I
    /// just order toothpaste?" when the mail called it "1 Personal Care item".
    public static let orderWords: Set<String> = [
        "order", "ordered", "ordering", "bought", "buy", "purchase", "purchased", "package",
        "packages", "parcel", "delivery", "delivered", "shipped", "shipment", "arriving",
        "arrive", "tracking",
    ]
    /// How far back an order counts as news.
    public static let recentOrderWindow: TimeInterval = 2 * 86_400

    public static let timeWords: Set<String> = [
        "weekend", "week", "tomorrow", "today", "tonight", "calendar", "schedule", "plans",
        "appointment", "appointments", "coming", "upcoming", "when", "month", "monday", "tuesday",
        "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
}

/// How much a search hands back: hits are entities, each with a few of the facts that matched.
public enum WorldSearchLimits {
    public static let defaultHits = 10
    public static let maximumHits = 50
    public static let factsPerEntity = 5
}
