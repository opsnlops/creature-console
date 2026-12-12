import Foundation
import Testing

@testable import Common

@Suite("AdHocExchange speaker fields")
struct AdHocExchangeSpeakerTests {

    static let dialogJSON = """
        {
            "session_id": "0b8f3f1e-8a70-4b8e-9d1a-2f5c6e7d8a9b",
            "creature_id": "beaky-1",
            "creature_name": "Beaky",
            "participants": [
                {"creature_id": "beaky-1", "creature_name": "Beaky", "audio_channel": 1},
                {"creature_id": "mango-1", "creature_name": "Mango", "audio_channel": 3}
            ],
            "stage_id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
            "status": "ready",
            "title": "Beaky - 20260820143012 - ufo",
            "transcript": "Look up! What? A UFO!",
            "duration_ms": 6000,
            "created_at": "2026-08-20T14:30:12Z",
            "parts": [
                {"index": 1, "animation_id": "a1", "text": "Look up!", "duration_ms": 2000,
                 "creature_id": "beaky-1", "creature_name": "Beaky"},
                {"index": 2, "animation_id": "a2", "text": "What?", "duration_ms": 2000,
                 "creature_id": "mango-1", "creature_name": "Mango"},
                {"index": 3, "animation_id": "a3", "text": "A UFO!", "duration_ms": 2000,
                 "creature_id": "beaky-1", "creature_name": "Beaky"}
            ]
        }
        """

    @Test("decodes each part's speaker, the cast and the stage")
    func decodesSpeakerFields() throws {
        let exchange = try JSONDecoder().decode(
            AdHocExchange.self, from: Data(Self.dialogJSON.utf8))

        #expect(exchange.parts.map(\.creatureId) == ["beaky-1", "mango-1", "beaky-1"])
        #expect(exchange.parts.map(\.creatureName) == ["Beaky", "Mango", "Beaky"])
        #expect(
            exchange.participants == [
                AdHocExchangeParticipant(
                    creatureId: "beaky-1", creatureName: "Beaky", audioChannel: 1),
                AdHocExchangeParticipant(
                    creatureId: "mango-1", creatureName: "Mango", audioChannel: 3),
            ])
        #expect(exchange.stageId == UUID(uuidString: "6f9619ff-8b86-d011-b42d-00c04fc964ff"))
    }

    @Test("parts without a speaker (pre-#186 records) belong to the exchange's creature")
    func missingSpeakerFallsBackToExchangeCreature() throws {
        let exchange = try JSONDecoder().decode(
            AdHocExchange.self, from: Data(AdHocExchangeTests.readyJSON.utf8))

        #expect(exchange.parts.allSatisfy { $0.creatureId == nil && $0.creatureName == nil })
        #expect(exchange.participants.isEmpty)
        #expect(exchange.stageId == nil)
        #expect(exchange.parts.map { exchange.speakerId(of: $0) } == ["beaky-1", "beaky-1"])
    }

    @Test("an empty speaker id or stage id reads as absent")
    func emptyValuesAreAbsent() throws {
        let json = """
            {
                "session_id": "abc",
                "creature_id": "beaky-1",
                "stage_id": "",
                "parts": [
                    {"index": 1, "animation_id": "a1", "text": "Hi.", "duration_ms": 1,
                     "creature_id": "", "creature_name": ""}
                ]
            }
            """
        let exchange = try JSONDecoder().decode(AdHocExchange.self, from: Data(json.utf8))
        #expect(exchange.stageId == nil)
        #expect(exchange.parts[0].creatureId == nil)
        #expect(exchange.parts[0].creatureName == nil)
        #expect(exchange.speakerId(of: exchange.parts[0]) == "beaky-1")
    }

    @Test("a participant without an audio channel still decodes")
    func participantWithoutChannel() throws {
        let participant = try JSONDecoder().decode(
            AdHocExchangeParticipant.self,
            from: Data(#"{"creature_id": "beaky-1", "creature_name": "Beaky"}"#.utf8))
        #expect(participant.audioChannel == nil)
        #expect(participant.id == "beaky-1")
    }

    @Test("round-trips the speaker fields")
    func roundTrips() throws {
        let original = try JSONDecoder().decode(
            AdHocExchange.self, from: Data(Self.dialogJSON.utf8))
        let decoded = try JSONDecoder().decode(
            AdHocExchange.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)

        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        #expect(object["stage_id"] as? String == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
    }

    @Test("a part with no speaker doesn't encode speaker keys")
    func partWithoutSpeakerOmitsKeys() throws {
        let part = AdHocExchangePart(index: 1, animationId: "a1", text: "Hi.", durationMs: 1)
        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(part)) as? [String: Any])
        #expect(object["creature_id"] == nil)
        #expect(object["creature_name"] == nil)
    }
}

@Suite("AdHocExchange speaker fields, edge cases")
struct AdHocExchangeSpeakerEdgeTests {

    @Test("a stage id that isn't a UUID reads as no stage")
    func invalidStageIsAbsent() throws {
        let json = #"{"session_id": "abc", "creature_id": "beaky-1", "stage_id": "not-a-uuid"}"#
        let exchange = try JSONDecoder().decode(AdHocExchange.self, from: Data(json.utf8))
        #expect(exchange.stageId == nil)
    }

    @Test("an empty speaker name reads as no name")
    func emptyNameIsAbsent() throws {
        let json = """
            {"index": 1, "animation_id": "a1", "text": "Hi.", "duration_ms": 1,
             "creature_id": "mango-1", "creature_name": ""}
            """
        let part = try JSONDecoder().decode(AdHocExchangePart.self, from: Data(json.utf8))
        #expect(part.creatureId == "mango-1")
        #expect(part.creatureName == nil)
    }

    @Test("an exchange with no cast doesn't encode a participants key")
    func emptyParticipantsOmitted() throws {
        let exchange = try JSONDecoder().decode(
            AdHocExchange.self, from: Data(AdHocExchangeTests.readyJSON.utf8))
        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(exchange)) as? [String: Any])
        #expect(object["participants"] == nil)
        #expect(object["stage_id"] == nil)
    }
}

@Suite("Extracting an exchange to a dialog")
struct AdHocExchangeDialogTests {

    private func part(
        _ index: UInt32, _ text: String, by speaker: CreatureIdentifier? = nil
    ) -> AdHocExchangePart {
        AdHocExchangePart(
            index: index, animationId: "a\(index)", text: text, durationMs: 1000,
            creatureId: speaker, creatureName: speaker.map { $0.capitalized })
    }

    private func exchange(
        _ parts: [AdHocExchangePart], title: String = "Scene",
        stageId: StageIdentifier? = nil, createdAt: Date? = nil
    ) -> AdHocExchange {
        AdHocExchange(
            sessionId: "session-1", creatureId: "beaky", creatureName: "Beaky",
            status: .ready, title: title, transcript: "", durationMs: 0,
            createdAt: createdAt, finishedAt: nil, parts: parts, stageId: stageId)
    }

    @Test("consecutive sentences by one speaker merge into one turn")
    func mergesConsecutiveSentences() {
        let turns = exchange([
            part(1, "Look up!", by: "beaky"),
            part(2, "Way up there.", by: "beaky"),
            part(3, "What?", by: "mango"),
            part(4, "I don't see it.", by: "mango"),
            part(5, "A UFO!", by: "beaky"),
        ]).dialogTurns

        #expect(
            turns == [
                DialogScriptTurn(creatureId: "beaky", text: "Look up! Way up there."),
                DialogScriptTurn(creatureId: "mango", text: "What? I don't see it."),
                DialogScriptTurn(creatureId: "beaky", text: "A UFO!"),
            ])
    }

    @Test("a single-creature exchange becomes a single turn")
    func singleCreatureIsOneTurn() throws {
        let exchange = try JSONDecoder().decode(
            AdHocExchange.self, from: Data(AdHocExchangeTests.readyJSON.utf8))
        #expect(
            exchange.dialogTurns == [
                DialogScriptTurn(
                    creatureId: "beaky-1", text: "Somebody is at the door! I wonder who it is.")
            ])
    }

    @Test("pre-#186 parts merge with explicit parts by the exchange's own creature")
    func fallbackSpeakerMergesWithExplicit() {
        let turns = exchange([
            part(1, "Hello."),
            part(2, "Hi again.", by: "beaky"),
            part(3, "Hey.", by: "mango"),
        ]).dialogTurns
        #expect(turns.map(\.creatureId) == ["beaky", "mango"])
        #expect(turns[0].text == "Hello. Hi again.")
    }

    @Test("parts are taken in index order, whatever order they arrive in")
    func sortsByIndex() {
        let turns = exchange([
            part(3, "Third.", by: "beaky"),
            part(1, "First.", by: "beaky"),
            part(2, "Second.", by: "mango"),
        ]).dialogTurns
        #expect(turns.map(\.text) == ["First.", "Second.", "Third."])
    }

    @Test("blank sentences are dropped and don't split a speaker's turn")
    func dropsBlankSentences() {
        let turns = exchange([
            part(1, "  One. ", by: "beaky"),
            part(2, "   ", by: "mango"),
            part(3, "Two.\n", by: "beaky"),
        ]).dialogTurns
        #expect(turns == [DialogScriptTurn(creatureId: "beaky", text: "One. Two.")])
    }

    @Test("an exchange with no sentences has no turns")
    func emptyExchangeHasNoTurns() {
        #expect(exchange([]).dialogTurns.isEmpty)
    }

    @Test("a merged turn never grows past the server's per-turn limit")
    func respectsTurnTextLimit() {
        let long = String(repeating: "a", count: DialogLimits.maxTurnText - 10)
        let turns = exchange([
            part(1, long, by: "beaky"),
            part(2, "This would overflow.", by: "beaky"),
            part(3, "Still Beaky.", by: "beaky"),
        ]).dialogTurns

        #expect(turns.count == 2)
        #expect(turns.allSatisfy { $0.creatureId == "beaky" })
        #expect(turns.allSatisfy { $0.text.count <= DialogLimits.maxTurnText })
        #expect(turns[1].text == "This would overflow. Still Beaky.")
    }

    @Test("the draft carries the title, the stage, the turns and a note on its source")
    func draftCarriesExchange() throws {
        let stage = UUID()
        let id = UUID()
        let created = try #require(
            ISO8601DateFormatter().date(from: "2026-08-20T14:30:12Z"))
        let source = exchange(
            [part(1, "Look up!", by: "beaky"), part(2, "What?", by: "mango")],
            title: "Beaky - 20260820143012 - ufo", stageId: stage, createdAt: created)

        let draft = source.dialogScriptDraft(id: id)

        #expect(draft.id == id)
        #expect(draft.title == "Beaky - 20260820143012 - ufo")
        #expect(draft.stageId == stage)
        #expect(draft.turns == source.dialogTurns)
        #expect(
            draft.notes
                == "Extracted from Creature World exchange session-1, recorded 2026-08-20T14:30:12Z."
        )
        #expect(draft.backgroundMusic == nil)
        #expect(draft.acceptedVoice == nil)
        #expect(draft.createdAt == nil)
    }

    @Test("an untitled exchange is titled after its cast")
    func untitledDraftNamesCast() {
        let draft = exchange(
            [
                part(1, "Hi.", by: "beaky"), part(2, "Yo.", by: "mango"),
                part(3, "Hm.", by: "beaky"),
            ],
            title: "  "
        ).dialogScriptDraft()
        #expect(draft.title == "Beaky, Mango — Creature World Exchange")
        #expect(draft.notes == "Extracted from Creature World exchange session-1.")
    }

    @Test("a very long title is trimmed to the dialog limit")
    func longTitleIsTrimmed() {
        let draft = exchange(
            [part(1, "Hi.")], title: String(repeating: "t", count: DialogLimits.maxTitle + 50)
        ).dialogScriptDraft()
        #expect(draft.title.count == DialogLimits.maxTitle)
    }

    @Test("the per-turn limit counts UTF-8 bytes, as the server does")
    func turnLimitCountsBytes() {
        // 1,000 four-byte characters: 1,000 characters but 4,000 bytes.
        let emoji = String(repeating: "🐦", count: 1_000)
        let turns = exchange([
            part(1, emoji, by: "beaky"),
            part(2, String(repeating: "b", count: 200), by: "beaky"),
        ]).dialogTurns

        #expect(turns.count == 2)
        #expect(turns.allSatisfy { $0.text.utf8.count <= DialogLimits.maxTurnText })
    }

    @Test("sentences are cleaned for speech before the limit is checked")
    func sanitizesBeforeMerging() {
        let turns = exchange([
            part(1, "Wait\u{2026}", by: "beaky"),
            part(2, "\u{201C}What?\u{201D}", by: "beaky"),
        ]).dialogTurns
        #expect(turns == [DialogScriptTurn(creatureId: "beaky", text: "Wait... \"What?\"")])
        // The editor sanitizes again on open; that must change nothing.
        let draft = exchange([part(1, "Wait\u{2026}", by: "beaky")]).dialogScriptDraft()
        #expect(draft.sanitizedForSpeech == draft)
    }

    @Test("a single sentence over the limit stays whole for the author to trim")
    func oversizedSentenceStaysWhole() {
        let long = String(repeating: "a", count: DialogLimits.maxTurnText + 10)
        let turns = exchange([part(1, long, by: "beaky"), part(2, "Next.", by: "beaky")])
            .dialogTurns
        #expect(turns.map(\.text) == [long, "Next."])
    }

    @Test("a speaker without a name on the part is named from the cast")
    func castNameFallsBackToParticipants() {
        let source = AdHocExchange(
            sessionId: "s", creatureId: "beaky", creatureName: "Beaky", status: .ready,
            title: "", transcript: "", durationMs: 0, createdAt: nil, finishedAt: nil,
            parts: [
                AdHocExchangePart(
                    index: 1, animationId: "a1", text: "Hi.", durationMs: 1, creatureId: "beaky"),
                AdHocExchangePart(
                    index: 2, animationId: "a2", text: "Yo.", durationMs: 1, creatureId: "mango"),
            ],
            participants: [
                AdHocExchangeParticipant(creatureId: "beaky", creatureName: "Beaky"),
                AdHocExchangeParticipant(creatureId: "mango", creatureName: "Mango"),
            ])
        #expect(source.dialogScriptDraft().title == "Beaky, Mango — Creature World Exchange")
    }

    @Test("control and bidi-override characters are cleaned out of the title")
    func titleIsCleaned() {
        let draft = exchange([part(1, "Hi.")], title: "Beaky\u{202E}evil\nline").dialogScriptDraft()
        #expect(draft.title == "Beakyevil line")
    }

    @Test("a long multi-byte title is cut to the byte limit on a character boundary")
    func multiByteTitleIsTrimmedOnBoundary() {
        let draft = exchange([part(1, "Hi.")], title: String(repeating: "é🐦", count: 100))
            .dialogScriptDraft()
        #expect(draft.title.utf8.count <= DialogLimits.maxTitle)
        #expect(draft.title.utf8.count > DialogLimits.maxTitle - 4)
        #expect(String(draft.title.utf8) == draft.title)
    }

    @Test("hasSpokenText tells whether any sentence has text")
    func hasSpokenText() {
        #expect(exchange([part(1, "Hi.")]).hasSpokenText)
        #expect(!exchange([part(1, "  \n ")]).hasSpokenText)
        #expect(!exchange([]).hasSpokenText)
    }
}
