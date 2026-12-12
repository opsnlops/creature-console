import Foundation
import Testing

@testable import Common

@Suite("Dialog job result + cache type")
struct DialogJobModelsTests {

    @Test("JobType decodes the dialog case")
    func decodesDialogJobType() throws {
        struct Wrapper: Decodable { let type: JobType }
        let data = #"{"type":"dialog"}"#.data(using: .utf8)!
        let wrapper = try JSONDecoder().decode(Wrapper.self, from: data)
        #expect(wrapper.type == .dialog)
        #expect(JobType.dialog.rawValue == "dialog")
    }

    @Test("DialogJobResult decodes from the job result JSON string")
    func decodesDialogJobResult() throws {
        let resultJSON = """
            {
              "animation_id": "400b47b2-4ab0-462f-8101-c81b5f187452",
              "number_of_frames": 1228,
              "milliseconds_per_frame": 20,
              "duration_seconds": 24.56,
              "persistence": "permanent",
              "autoplayed": false
            }
            """
        let completion = JobCompletion(
            jobId: "j1", jobType: .dialog, status: .completed, result: resultJSON, details: nil)
        let result = completion.decodeResult(as: DialogJobResult.self)
        #expect(result?.animationId == "400b47b2-4ab0-462f-8101-c81b5f187452")
        #expect(result?.numberOfFrames == 1228)
        #expect(result?.millisecondsPerFrame == 20)
        #expect(result?.durationSeconds == 24.56)
        #expect(result?.persistence == "permanent")
        #expect(result?.autoplayed == false)
    }

    @Test("CacheType decodes the dialog-script-list case")
    func decodesDialogCacheType() throws {
        struct Wrapper: Decodable { let cache_type: CacheType }
        let data = #"{"cache_type":"dialog-script-list"}"#.data(using: .utf8)!
        let wrapper = try JSONDecoder().decode(Wrapper.self, from: data)
        #expect(wrapper.cache_type == .dialogScriptList)
        #expect(CacheType.dialogScriptList.rawValue == "dialog-script-list")
    }
}

@Suite("Dialog validation limits")
struct DialogLimitsTests {

    @Test("limits match the server constants")
    func limitsMatchServer() {
        #expect(DialogLimits.maxTurns == 200)
        #expect(DialogLimits.maxTurnText == 4096)
        #expect(DialogLimits.maxTitle == 256)
        #expect(DialogLimits.maxNotes == 16384)
    }
}

@Suite("Dialog script size limits")
struct DialogScriptLimitProblemTests {

    private func script(
        title: String = "Scene", notes: String = "", turns: [String] = ["Hello."]
    ) -> DialogScript {
        DialogScript(
            id: UUID(), title: title, notes: notes,
            turns: turns.map { DialogScriptTurn(creatureId: "beaky", text: $0) })
    }

    @Test("a script within every limit has no problem")
    func validScript() {
        #expect(script().limitProblem == nil)
    }

    @Test("text is measured in UTF-8 bytes, as the server does")
    func measuresBytes() {
        #expect(DialogLimits.length(of: "abc") == 3)
        #expect(DialogLimits.length(of: "é") == 2)
        #expect(DialogLimits.length(of: "🐦") == 4)
    }

    @Test("a title under the limit in characters but over it in bytes is refused")
    func titleCountsBytes() throws {
        // 100 characters, 400 bytes.
        let problem = try #require(script(title: String(repeating: "🐦", count: 100)).limitProblem)
        #expect(problem.contains("Title is too long: 400 of 256 bytes"))
        #expect(script(title: String(repeating: "a", count: 256)).limitProblem == nil)
    }

    @Test("notes are measured in bytes")
    func notesCountBytes() throws {
        let notes = String(repeating: "é", count: DialogLimits.maxNotes / 2 + 1)
        let problem = try #require(script(notes: notes).limitProblem)
        #expect(problem.hasPrefix("Notes are too long: 16386 of 16384 bytes"))
    }

    @Test("a turn over the limit in bytes is refused and named by position")
    func turnCountsBytes() throws {
        let fat = String(repeating: "🐦", count: DialogLimits.maxTurnText / 4 + 1)
        let problem = try #require(script(turns: ["Fine.", fat]).limitProblem)
        #expect(problem.hasPrefix("Turn 2 is too long: 4100 of 4096 bytes"))
        let exact = String(repeating: "🐦", count: DialogLimits.maxTurnText / 4)
        #expect(script(turns: [exact]).limitProblem == nil)
    }

    @Test("the structural rules still apply")
    func structuralRules() {
        #expect(script(title: "  ").limitProblem == "Title cannot be empty.")
        #expect(script(turns: []).limitProblem == "Add at least one turn.")
        #expect(script(turns: ["ok", " \n"]).limitProblem == "Every turn needs some text.")
        #expect(
            script(turns: Array(repeating: "Hi.", count: DialogLimits.maxTurns + 1)).limitProblem
                == "Too many turns (max \(DialogLimits.maxTurns)).")
    }
}
