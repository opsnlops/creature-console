import Foundation

extension DialogScript {

    /// The first reason the server would refuse this script on its size limits, or `nil` if it
    /// fits — checked locally so the editor can say so before a round trip.
    ///
    /// Text lengths are UTF-8 bytes, as the server measures them (``DialogLimits/length(of:)``).
    /// Check the script as it will be sent, i.e. after ``sanitizedForSpeech``.
    public var limitProblem: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Title cannot be empty."
        }
        if DialogLimits.length(of: title) > DialogLimits.maxTitle {
            return Self.tooLong("Title is", DialogLimits.length(of: title), DialogLimits.maxTitle)
        }
        if DialogLimits.length(of: notes) > DialogLimits.maxNotes {
            return Self.tooLong("Notes are", DialogLimits.length(of: notes), DialogLimits.maxNotes)
        }
        if turns.isEmpty {
            return "Add at least one turn."
        }
        if turns.count > DialogLimits.maxTurns {
            return "Too many turns (max \(DialogLimits.maxTurns))."
        }
        if turns.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        ) {
            return "Every turn needs some text."
        }
        if let index = turns.firstIndex(where: {
            DialogLimits.length(of: $0.text) > DialogLimits.maxTurnText
        }) {
            return Self.tooLong(
                "Turn \(index + 1) is", DialogLimits.length(of: turns[index].text),
                DialogLimits.maxTurnText)
        }
        return nil
    }

    private static func tooLong(_ subject: String, _ length: Int, _ limit: Int) -> String {
        "\(subject) too long: \(length) of \(limit) bytes. Accented letters and emoji take more than one byte each."
    }
}
