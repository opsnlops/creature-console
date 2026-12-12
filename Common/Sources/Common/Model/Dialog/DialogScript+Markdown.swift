import Foundation

extension DialogScript {

    /// The script as Markdown for pasting into a video script: the title as a heading, then one
    /// paragraph per turn, led by the speaker's name in bold.
    ///
    /// ```
    /// # Beaky and Mango — UFO sighting
    ///
    /// **Beaky:** [excited] Look up!
    ///
    /// **Mango:** What?
    /// ```
    ///
    /// Author notes are left out — they're about the scene, not part of it. Whitespace inside a
    /// turn collapses to single spaces, so a stray blank line can't split a turn in two.
    /// - Parameter creatureName: the display name for a turn's creature id.
    public func markdown(creatureName: (CreatureIdentifier) -> String) -> String {
        var blocks: [String] = []
        let heading = Self.collapsingWhitespace(title)
        if !heading.isEmpty {
            blocks.append("# \(heading)")
        }
        for turn in turns {
            let text = Self.collapsingWhitespace(turn.text)
            guard !text.isEmpty else { continue }
            let name = Self.collapsingWhitespace(creatureName(turn.creatureId))
            blocks.append("**\(name.isEmpty ? "Unknown" : name):** \(text)")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private static func collapsingWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
