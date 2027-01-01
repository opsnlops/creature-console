import SwiftUI
import WorldCore

/// Something April can ask the birds to let be for a while: the cameras (#220), a game (#272),
/// or everything she says (#357).
struct QuietKind: Identifiable, Hashable, Sendable {
    let predicate: String
    let title: String
    let systemImage: String
    /// What doesn't happen while it is on.
    let effect: String
    /// What to say to a bird to turn it on.
    let ask: String

    var id: String { predicate }

    /// Only what something obeys.
    static let all = [
        QuietKind(
            predicate: WorldFacts.camerasQuiet, title: "Cameras", systemImage: "video.slash",
            effect: "The birds don't bring up what the cameras see. It is still recorded.",
            ask: "Beaky, ignore the cameras for the next hour."),
        QuietKind(
            predicate: WorldFacts.gamesQuiet, title: "Games", systemImage: "football",
            effect: "The birds don't bring up the game. The score is still kept.",
            ask: "Beaky, ignore the game for the next hour."),
        QuietKind(
            predicate: WorldFacts.hearingQuiet, title: "Microphones", systemImage: "mic.slash",
            effect: "Nothing said aloud is turned into text. Typing still works.",
            ask: "Beaky, ignore what I say for the next hour."),
    ]
}

/// One that is on now.
struct ActiveQuiet: Identifiable, Hashable, Sendable {
    let kind: QuietKind
    let house: EntityID
    let reason: String
    let since: Date
    /// Nil when it lasts until someone ends it.
    let until: Date?

    var id: String { "\(house.rawValue) \(kind.predicate)" }

    /// The quiets in force at `now`. A null fact is how one is ended, so it is not one.
    static func among(_ facts: [Fact], at now: Date) -> [ActiveQuiet] {
        QuietKind.all.flatMap { kind in
            facts.compactMap { fact in
                guard fact.predicate == kind.predicate, fact.supersededBy == nil,
                    fact.value != .null, fact.validTo.map({ $0 > now }) ?? true
                else { return nil }
                var reason = ""
                if case .string(let words) = fact.value { reason = words }
                return ActiveQuiet(
                    kind: kind, house: fact.subjectID, reason: reason, since: fact.validFrom,
                    until: fact.validTo)
            }
        }
    }
}

/// April's kill switches: which are on, why, how long each has left, and a button to end it (#356).
struct QuietPanel: View {
    let store: WorldStore

    var body: some View {
        let active = store.activeQuiets
        List(QuietKind.all) { kind in
            let on = active.filter { $0.kind == kind }
            if on.isEmpty {
                QuietRow(kind: kind, quiet: nil) {}
            }
            ForEach(on) { quiet in
                QuietRow(kind: kind, quiet: quiet) {
                    await store.forget(quiet.house, kind.predicate)
                }
            }
        }
        .animation(.default, value: active)
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await store.refreshFactsAndTimers() }
                }
            }
        }
    }
}

private struct QuietRow: View {
    let kind: QuietKind
    let quiet: ActiveQuiet?
    let end: () async -> Void
    @State private var ending = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(quiet == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(kind.title).font(.headline)
                    Text(quiet == nil ? "off" : "quiet")
                        .font(.caption2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .glassEffect(
                            .regular.tint((quiet == nil ? Color.gray : .orange).opacity(0.2)),
                            in: .capsule)
                }
                if let quiet {
                    if !quiet.reason.isEmpty {
                        Text("“\(quiet.reason)”")
                    }
                    Text(kind.effect)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("To turn it on, say “\(kind.ask)”")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let quiet {
                VStack(alignment: .trailing, spacing: 4) {
                    if let until = quiet.until {
                        Text(timerInterval: quiet.since...max(quiet.since, until), countsDown: true)
                            .font(.title2.monospacedDigit())
                        Text("until \(until, format: .dateTime.weekday().hour().minute())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("until it is ended")
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
                Button("End Now", systemImage: "bell") {
                    ending = true
                    Task {
                        await end()
                        ending = false
                    }
                }
                .buttonStyle(.glass)
                .disabled(ending)
                .help("End this quiet now, as if its time had run out")
            }
        }
        .padding(.vertical, 6)
    }
}
