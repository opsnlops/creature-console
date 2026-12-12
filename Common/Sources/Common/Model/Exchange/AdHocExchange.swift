import Foundation

/// The lifecycle of a streamed ad-hoc exchange.
///
/// The server treats these as an open set of labels, so decoding is lenient:
/// a value this build doesn't know collapses to `.unknown` instead of failing
/// the whole payload.
public enum ExchangeStatus: String, Codable, Sendable, CaseIterable {
    case streaming
    case ready
    case partial
    case failed
    case unknown

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = ExchangeStatus(rawValue: value) ?? .unknown
    }
}

/// One sentence of a streamed ad-hoc exchange, in playback order.
public struct AdHocExchangePart: Codable, Equatable, Sendable, Identifiable {
    public let index: UInt32
    public let animationId: AnimationIdentifier
    public let text: String
    public let durationMs: UInt64
    /// Who said this sentence (creature-server#186). `nil` on records written before streamed
    /// dialogs existed — those are single-creature, so the exchange's own creature said it.
    /// Use ``AdHocExchange/speakerId(of:)`` rather than reading this directly.
    public let creatureId: CreatureIdentifier?
    /// The speaker's name when the sentence was said; `nil` alongside ``creatureId``.
    public let creatureName: String?

    public var id: UInt32 { index }

    enum CodingKeys: String, CodingKey {
        case index
        case animationId = "animation_id"
        case text
        case durationMs = "duration_ms"
        case creatureId = "creature_id"
        case creatureName = "creature_name"
    }

    public init(
        index: UInt32, animationId: AnimationIdentifier, text: String, durationMs: UInt64,
        creatureId: CreatureIdentifier? = nil, creatureName: String? = nil
    ) {
        self.index = index
        self.animationId = animationId
        self.text = text
        self.durationMs = durationMs
        self.creatureId = creatureId
        self.creatureName = creatureName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = try container.decode(UInt32.self, forKey: .index)
        animationId = try container.decode(AnimationIdentifier.self, forKey: .animationId)
        text = try container.decode(String.self, forKey: .text)
        durationMs = try container.decode(UInt64.self, forKey: .durationMs)
        // The server writes "" for "unknown speaker" in some paths; treat it as absent so the
        // exchange's own creature applies.
        creatureId = try container.decodeIfPresent(CreatureIdentifier.self, forKey: .creatureId)
            .flatMap { $0.isEmpty ? nil : $0 }
        // A name only means something alongside a speaker; "" is no name, so the cast list
        // can supply one.
        creatureName =
            creatureId == nil
            ? nil
            : try container.decodeIfPresent(String.self, forKey: .creatureName)
                .flatMap { $0.isEmpty ? nil : $0 }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(index, forKey: .index)
        try container.encode(animationId, forKey: .animationId)
        try container.encode(text, forKey: .text)
        try container.encode(durationMs, forKey: .durationMs)
        try container.encodeIfPresent(creatureId, forKey: .creatureId)
        try container.encodeIfPresent(creatureName, forKey: .creatureName)
    }
}

/// One creature taking part in a streamed exchange (creature-server#186).
public struct AdHocExchangeParticipant: Codable, Equatable, Sendable, Identifiable {
    public let creatureId: CreatureIdentifier
    public let creatureName: String
    /// The creature's 1-based lane in the stitched multichannel WAV. `nil` when the server
    /// synthesizes the cast of a record written before #186.
    public let audioChannel: UInt16?

    public var id: CreatureIdentifier { creatureId }

    enum CodingKeys: String, CodingKey {
        case creatureId = "creature_id"
        case creatureName = "creature_name"
        case audioChannel = "audio_channel"
    }

    public init(creatureId: CreatureIdentifier, creatureName: String, audioChannel: UInt16? = nil) {
        self.creatureId = creatureId
        self.creatureName = creatureName
        self.audioChannel = audioChannel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        creatureId = try container.decode(CreatureIdentifier.self, forKey: .creatureId)
        creatureName = try container.decodeIfPresent(String.self, forKey: .creatureName) ?? ""
        audioChannel = try container.decodeIfPresent(UInt16.self, forKey: .audioChannel)
    }
}

/// One streamed ad-hoc session — everything a creature said in one
/// creature-agent-driven conversation turn, stitched by the server into a
/// single fully-tagged file (creature-server#150).
///
/// Session ids stay `String` (matching `StreamingAdHocDTO`): the server
/// compares them as strings, and round-tripping through `UUID` would
/// uppercase them.
public struct AdHocExchange: Codable, Equatable, Sendable, Identifiable {
    public let sessionId: String
    public let creatureId: CreatureIdentifier
    public let creatureName: String
    public let status: ExchangeStatus
    public let title: String
    public let transcript: String
    public let durationMs: UInt64
    public let createdAt: Date?
    public let finishedAt: Date?
    public let parts: [AdHocExchangePart]
    /// The whole exchange as one multi-track ad-hoc animation whose sound is the
    /// stitched WAV, so replaying it lines the creatures up with that WAV exactly
    /// (creature-console#322). `nil` while streaming, on records written before the
    /// server saved it, and once the ad-hoc TTL has expired it. The replay route
    /// builds it on demand when it's missing, so `nil` doesn't mean "can't replay".
    public let animationId: AnimationIdentifier?
    /// The whole cast, in the order the server lists it (creature-server#186). The server
    /// synthesizes a one-creature cast for records written before #186; an older server that
    /// sends nothing decodes as empty.
    public let participants: [AdHocExchangeParticipant]
    /// The stage the dialog was aimed on, if one was bound.
    public let stageId: StageIdentifier?

    public var id: String { sessionId }

    enum CodingKeys: String, CodingKey {
        case sessionId = "session_id"
        case creatureId = "creature_id"
        case creatureName = "creature_name"
        case status
        case title
        case transcript
        case durationMs = "duration_ms"
        case createdAt = "created_at"
        case finishedAt = "finished_at"
        case parts
        case animationId = "animation_id"
        case participants
        case stageId = "stage_id"
    }

    public init(
        sessionId: String,
        creatureId: CreatureIdentifier,
        creatureName: String,
        status: ExchangeStatus,
        title: String,
        transcript: String,
        durationMs: UInt64,
        createdAt: Date?,
        finishedAt: Date?,
        parts: [AdHocExchangePart],
        animationId: AnimationIdentifier? = nil,
        participants: [AdHocExchangeParticipant] = [],
        stageId: StageIdentifier? = nil
    ) {
        self.sessionId = sessionId
        self.creatureId = creatureId
        self.creatureName = creatureName
        self.status = status
        self.title = title
        self.transcript = transcript
        self.durationMs = durationMs
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.parts = parts
        self.animationId = animationId
        self.participants = participants
        self.stageId = stageId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try container.decode(String.self, forKey: .sessionId)
        creatureId = try container.decode(CreatureIdentifier.self, forKey: .creatureId)
        creatureName = try container.decodeIfPresent(String.self, forKey: .creatureName) ?? ""
        status = try container.decodeIfPresent(ExchangeStatus.self, forKey: .status) ?? .unknown
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        transcript = try container.decodeIfPresent(String.self, forKey: .transcript) ?? ""
        durationMs = try container.decodeIfPresent(UInt64.self, forKey: .durationMs) ?? 0
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
            .flatMap(AdHocExchange.parse)
        finishedAt = try container.decodeIfPresent(String.self, forKey: .finishedAt)
            .flatMap(AdHocExchange.parse)
        parts = try container.decodeIfPresent([AdHocExchangePart].self, forKey: .parts) ?? []
        animationId = try container.decodeIfPresent(AnimationIdentifier.self, forKey: .animationId)
            .flatMap { $0.isEmpty ? nil : $0 }
        participants =
            try container.decodeIfPresent([AdHocExchangeParticipant].self, forKey: .participants)
            ?? []
        // Like a dialog script's stage, "" (or anything that isn't a UUID) means "no stage"
        // rather than a failed decode.
        stageId = try container.decodeIfPresent(String.self, forKey: .stageId).flatMap {
            UUID(uuidString: $0)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionId, forKey: .sessionId)
        try container.encode(creatureId, forKey: .creatureId)
        try container.encode(creatureName, forKey: .creatureName)
        try container.encode(status, forKey: .status)
        try container.encode(title, forKey: .title)
        try container.encode(transcript, forKey: .transcript)
        try container.encode(durationMs, forKey: .durationMs)
        if let createdAt {
            try container.encode(AdHocExchange.format(createdAt), forKey: .createdAt)
        }
        if let finishedAt {
            try container.encode(AdHocExchange.format(finishedAt), forKey: .finishedAt)
        }
        try container.encode(parts, forKey: .parts)
        try container.encodeIfPresent(animationId, forKey: .animationId)
        if !participants.isEmpty {
            try container.encode(participants, forKey: .participants)
        }
        try container.encodeIfPresent(stageId?.uuidString.lowercased(), forKey: .stageId)
    }

    /// The server emits whole-second ISO8601 (`2026-08-20T14:30:12Z`), but other
    /// list endpoints use fractional seconds — accept both.
    private static func parse(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: value)
    }

    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
