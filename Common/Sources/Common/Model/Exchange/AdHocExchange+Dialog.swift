import Foundation

/// Promoting a streamed Creature World exchange into an editable dialog script
/// (creature-console#324).
///
/// An exchange is a conversation that already happened, one sentence per part. A dialog script is
/// a scene to be voiced again, one turn per speaker change. Extraction maps the first onto the
/// second so an exchange worth keeping outlives the ad-hoc TTL as an ordinary dialog — with lines
/// that can be tweaked, a stage of the author's choosing and freshly rendered voices.
extension AdHocExchange {

    /// Who said `part`: its own speaker when the server recorded one (creature-server#186),
    /// otherwise the exchange's creature — records from before #186 are single-creature.
    public func speakerId(of part: AdHocExchangePart) -> CreatureIdentifier {
        part.creatureId ?? creatureId
    }

    /// A cheap check that some sentence has something to say, for enabling UI without building
    /// ``dialogTurns`` on every redraw. (A sentence of nothing but invisible formatting passes
    /// here and is still dropped by the turns.)
    public var hasSpokenText: Bool {
        parts.contains { part in part.text.contains { !$0.isWhitespace } }
    }

    /// The exchange's sentences as dialog turns, in playback order.
    ///
    /// Each sentence is cleaned with ``DialogSpeechTextSanitizer`` first — the same cleanup the
    /// editor applies before saving — so the limit check below sees the text that will be sent.
    /// Consecutive sentences by the same speaker become one turn, joined with a space: a new turn
    /// starts only when the speaker changes. The one exception is a merge that would grow a turn
    /// past ``DialogLimits/maxTurnText`` UTF-8 bytes (the server measures bytes) — the same
    /// speaker then carries on in a new turn. A single sentence already over the limit stays
    /// whole, for the author to trim. Blank sentences are dropped.
    public var dialogTurns: [DialogScriptTurn] {
        var turns: [DialogScriptTurn] = []
        for part in orderedParts {
            let text = DialogSpeechTextSanitizer.sanitize(part.text)
            guard !text.isEmpty else { continue }
            let speaker = speakerId(of: part)
            if let last = turns.last, last.creatureId == speaker,
                last.text.utf8.count + 1 + text.utf8.count <= DialogLimits.maxTurnText
            {
                turns[turns.count - 1].text += " " + text
            } else {
                turns.append(DialogScriptTurn(creatureId: speaker, text: text))
            }
        }
        return turns
    }

    /// A new, unsaved dialog script holding this exchange's conversation.
    ///
    /// It keeps the exchange's stage as a starting point (the editor lets the author pick the one
    /// that matches the set) and notes where it came from, since the exchange itself expires.
    /// - Parameter id: the client-side id used until the server stamps its own on create.
    public func dialogScriptDraft(id: DialogScriptIdentifier = UUID()) -> DialogScript {
        DialogScript(
            id: id,
            title: Self.truncated(dialogDraftTitle, toUTF8Bytes: DialogLimits.maxTitle),
            notes: dialogDraftNotes,
            turns: dialogTurns,
            stageId: stageId
        )
    }

    private var orderedParts: [AdHocExchangePart] {
        parts.sorted { $0.index < $1.index }
    }

    /// The exchange's own title, or — while it has none — one built from the cast. Cleaned like
    /// speech text, so control and bidi-override characters from generated text can't distort
    /// how the title displays.
    private var dialogDraftTitle: String {
        let cleaned = DialogSpeechTextSanitizer.sanitize(title)
        if !cleaned.isEmpty { return cleaned }
        let names = castNames
        return names.isEmpty
            ? "Creature World Exchange"
            : "\(names.joined(separator: ", ")) — Creature World Exchange"
    }

    private var dialogDraftNotes: String {
        var notes = "Extracted from Creature World exchange \(sessionId)"
        if let createdAt {
            notes += ", recorded \(Self.format(createdAt))"
        }
        return notes + "."
    }

    /// Everyone who spoke, in order of first appearance, by name.
    private var castNames: [String] {
        var seen: Set<CreatureIdentifier> = []
        var names: [String] = []
        for part in orderedParts {
            let speaker = speakerId(of: part)
            guard seen.insert(speaker).inserted else { continue }
            let name =
                part.creatureName
                ?? participants.first(where: { $0.creatureId == speaker })?.creatureName
                ?? (speaker == creatureId ? creatureName : "")
            if !name.isEmpty { names.append(name) }
        }
        return names
    }

    /// The longest prefix of `text` that fits in `limit` UTF-8 bytes, cut on a character
    /// boundary so no character is split.
    static func truncated(_ text: String, toUTF8Bytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var result = ""
        var bytes = 0
        for character in text {
            let size = character.utf8.count
            guard bytes + size <= limit else { break }
            result.append(character)
            bytes += size
        }
        return result
    }
}
