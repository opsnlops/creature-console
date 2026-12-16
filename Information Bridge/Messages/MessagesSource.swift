import Foundation
import Observability
import WorldCore
import os

/// Step 6 of the plan: what people tell April by text. Every minute, whatever is new in
/// Messages' database is read; only texts from people April has mapped (and the senders she
/// allows by number - the carriers) are looked at, and only by the on-device model, which says what
/// kind of thing each is - on the way, a request, news, a delivery - in a few words. The world
/// gets those words on the person, for as long as they matter; the text itself is never
/// written down and never leaves the Mac. April's own texts are skipped. Group chats are off
/// unless she says otherwise.
actor MessagesSource {
    typealias Cast = @Sendable (WorldEventEnvelope) async throws -> Void
    /// Everything after a row; with no row yet, everything since a date.
    typealias Fetch = @Sendable (_ afterRowID: Int64?, _ since: Date) async throws -> [TextMessage]
    /// The message, the sender's name, and the lines of the thread before it.
    typealias Distill = @Sendable (TextMessage, String, [String]) async -> MessageReading?
    typealias Resolver = @Sendable () async -> PersonResolver
    /// Why the model cannot read right now, or nil when it can.
    typealias ModelCheck = @Sendable () -> String?
    /// A carrier's word for the order book: the order it joined, or nil when none has its
    /// tracking number (or the mail is off).
    typealias Hear = @Sendable (CarrierWord) async -> EntityID?

    static let sourceName = "messages"
    /// Every step, as it goes, for Xcode's console: what was read, what it became. The words
    /// of a text are `.private` - shown while a debugger is attached, redacted in the system
    /// log, never in a log archive.
    static let log = Logger(subsystem: "io.opsnlops.Information-Bridge", category: "messages")
    static let interval: Duration = .seconds(60)
    /// A first run reads only the last day unless April says otherwise; nothing said before
    /// the Bridge was listening is a fact about now, and what has run out is never cast.
    private let firstRunLookback: TimeInterval

    private let house: EntityID
    private let zone: TimeZone
    private let fetch: Fetch
    private let distill: Distill
    private let modelCheck: ModelCheck
    private let resolver: Resolver
    private let cast: Cast
    private let hear: Hear
    private let ledger: FactLedger
    private let stateFile: URL
    private let logFile: URL
    private var readGroupChats: Bool
    /// Senders read even when no card is mapped to them, by phone key: the carriers, and
    /// whatever April allows from the Senders window.
    private var senders: [String: TextSender]
    private var state = State()
    /// The last few lines of each thread, both sides, kept only in memory - the model reads a
    /// reply in the light of what came before, and nothing of it is ever written down.
    private var threads: [String: [String]] = [:]
    /// A read in progress; another asked for meanwhile waits its turn rather than running
    /// alongside and reading the same rows twice.
    private var polling = false
    private(set) var status = SourceStatus(state: .on)
    private var observers: [UUID: AsyncStream<SourceStatus>.Continuation] = [:]
    private var worker: Task<Void, Never>?

    private struct State: Codable {
        var lastRowID: Int64?
        var told: [MessageTold] = []
        /// Who texted and was skipped unread, by phone key, so April can allow them from the
        /// window without typing a number from her phone. Never the words.
        var skipped: [String: SkippedSender] = [:]
    }

    init(
        directory: URL, house: EntityID, zone: TimeZone = .current, readGroupChats: Bool,
        senders: [TextSender], lookbackDays: Int = 1,
        fetch: @escaping Fetch,
        distill: @escaping Distill = { await MessageDistiller().read($0, sender: $1, context: $2) },
        modelCheck: @escaping ModelCheck = { MessageDistiller.unavailableReason() },
        resolver: @escaping Resolver,
        hear: @escaping Hear = { _ in nil },
        cast: @escaping Cast
    ) {
        self.modelCheck = modelCheck
        self.hear = hear
        self.house = house
        self.zone = zone
        self.readGroupChats = readGroupChats
        firstRunLookback = TimeInterval(max(1, lookbackDays)) * 86_400
        self.senders = Dictionary(
            senders.map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        ).filter { !$0.key.isEmpty }
        self.fetch = fetch
        self.distill = distill
        self.resolver = resolver
        self.cast = cast
        ledger = FactLedger(source: Self.sourceName, directory: directory)
        stateFile = directory.appending(path: "messages-state.json")
        logFile = directory.appending(path: "message-readings.log")
        if let data = try? Data(contentsOf: stateFile),
            let saved = try? WorldJSON.makeDecoder().decode(State.self, from: data)
        {
            state = saved
        }
    }

    /// What the texts have told the Bridge lately, newest first - for the window.
    var told: [MessageTold] { state.told.sorted { $0.said > $1.said } }

    /// Who texted lately and was not read, latest first - for the window, where April can
    /// allow one.
    var skippedSenders: [SkippedSender] {
        state.skipped.values.sorted { $0.lastAt > $1.lastAt }
    }

    func start() {
        guard worker == nil else { return }
        worker = Task {
            while !Task.isCancelled {
                await self.poll()
                try? await Pace.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        status.state = .off
        publish()
    }

    func updates() -> AsyncStream<SourceStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            observers[id] = continuation
            continuation.yield(status)
            continuation.onTermination = { _ in Task { await self.forget(id) } }
        }
    }

    private func forget(_ id: UUID) { observers[id] = nil }

    /// Forgets the checkpoint and everything told, and reads the look-back window again, as a
    /// first read would; whatever is not told again is taken back from the world.
    func startOver() async {
        state.lastRowID = nil
        state.told = []
        threads = [:]
        Self.log.notice("Messages: starting over")
        await poll()
    }

    func poll(now: Date = Date()) async {
        // One span per run, so Honeycomb shows when each source read and how long it took.
        await withSpan("bridge.messages.poll") { span in
            span.attributes["bridge.source"] = "messages"
            await read(now: now, span: span)
        }
    }

    private func read(now: Date, span: any Span) async {
        guard !polling else { return }
        polling = true
        defer { polling = false }
        if let reason = modelCheck() {
            Self.log.error("Messages: not reading - \(reason, privacy: .public)")
            status = SourceStatus(state: .degraded(reason), lastRunAt: now)
            publish()
            return
        }
        do {
            if let last = state.lastRowID {
                Self.log.notice("Messages: reading rows after \(last)")
            } else {
                Self.log.notice(
                    "Messages: first read, the last \(Int(self.firstRunLookback / 86_400)) day(s) only"
                )
            }
            let messages = try await fetch(
                state.lastRowID, now.addingTimeInterval(-firstRunLookback))
            Self.log.notice("Messages: \(messages.count) new row\(messages.count == 1 ? "" : "s")")
            span.attributes["messages.rows"] = messages.count
            let resolver = await resolver()
            var read = 0
            for message in messages {
                state.lastRowID = max(state.lastRowID ?? 0, message.rowID)
                // The first run skips the past: a text from last week is not news tonight.
                guard message.date > now.addingTimeInterval(-firstRunLookback),
                    !message.text.isEmpty, readGroupChats || !message.isGroupChat
                else {
                    Self.log.debug(
                        "Messages: row \(message.rowID) skipped (\(message.isGroupChat ? "group chat" : message.text.isEmpty ? "no words" : "too old", privacy: .public))"
                    )
                    continue
                }
                let allowed = senders[TextSender.key(message.handle)]
                // A business chat's agent is never a person, whatever its handle looks like.
                let person =
                    TextSender.isBusinessChat(message.handle)
                    ? nil : resolver.person(handle: message.handle)
                let sender =
                    message.isFromMe ? "April" : Self.name(of: person, allowed: allowed)
                // The thread so far, for the model: April's own lines included, so a reply
                // reads as a reply. Only threads with someone April knows are kept at all.
                let context = threads[message.chatIdentifier] ?? []
                if person != nil || allowed != nil {
                    threads[message.chatIdentifier] =
                        Array(
                            (context + ["\(sender): \(message.text)"]).suffix(
                                MessageDistiller.contextLines))
                }
                guard !message.isFromMe else {
                    Self.log.debug("Messages: row \(message.rowID) skipped (from April)")
                    continue
                }
                guard person != nil || allowed != nil else {
                    Self.log.notice(
                        "Messages: row \(message.rowID) from \(message.handle, privacy: .private) - nobody April has mapped, skipped unread"
                    )
                    // Group chats have no one sender to allow; an email handle is someone
                    // with a card to map, not a number to allow - but a business chat's
                    // agent is a sender to allow, and is offered like a number.
                    let key = TextSender.key(message.handle)
                    if !message.isGroupChat, !key.isEmpty {
                        state.skipped[
                            key,
                            default: SkippedSender(
                                handle: message.handle, count: 0, lastAt: message.date)
                        ].note(message.date)
                    }
                    continue
                }
                read += 1
                // How long the text took to reach the Bridge: the poll's time less the time
                // Messages stamped on it. A big lag with steady polls is Messages delivering
                // late; a gap between polls is the Bridge (#212).
                span.addEvent(
                    SpanEvent(
                        name: "message.read",
                        attributes: [
                            "message.row_id": .int64(message.rowID),
                            "message.lag_seconds": .double(now.timeIntervalSince(message.date)),
                            "message.from": .string(person?.rawValue ?? "an allowed sender"),
                        ]))
                Self.log.notice(
                    "Messages: row \(message.rowID) from \(person?.rawValue ?? "a carrier", privacy: .public) (\(message.handle, privacy: .private)): \"\(message.text, privacy: .private)\" - asking the model"
                )
                guard let reading = await distill(message, sender, context),
                    reading.kind != .nothing, !reading.what.isEmpty
                else {
                    Self.log.notice("Messages: row \(message.rowID) - nothing to tell")
                    log(message, became: "nothing", now: now)
                    continue
                }
                Self.log.notice(
                    "Messages: row \(message.rowID) - \(reading.kind.rawValue, privacy: .public): \"\(reading.what, privacy: .public)\" \(reading.when, privacy: .public)"
                )
                let kind: MessageTold.Kind
                switch reading.kind {
                case .visit: kind = .visit
                case .request: kind = .request
                case .news: kind = .news
                case .delivery: kind = .delivery
                case .notice: kind = .notice
                case .nothing: continue
                }
                // An allowed sender - a carrier, a pharmacy - says a package came or tells her
                // something to act on; a friend's text is a visit, a request, or news.
                let fromABusiness: Set<MessageTold.Kind> = [.delivery, .notice]
                guard fromABusiness.contains(kind) == (person == nil) else {
                    log(message, became: "\(kind.rawValue), ignored", now: now)
                    continue
                }
                // A carrier's "delivered" with a tracking number is the order's own news: the
                // order book takes it, and the world's delivery rule says what came - the
                // robot parts, not "a package" - and ends the expectation (#338).
                if kind == .delivery, person == nil,
                    let tracking = CarrierTracking.number(in: message.text)
                {
                    let word = CarrierWord(
                        carrier: allowed?.name ?? "the carrier", tracking: tracking,
                        status: .delivered, said: message.date)
                    if let order = await hear(word) {
                        Self.log.notice(
                            "Messages: row \(message.rowID) - \(order.rawValue, privacy: .public) delivered"
                        )
                        log(message, became: "delivery: \(order.rawValue) delivered", now: now)
                        continue
                    }
                }
                let subject =
                    person
                    ?? (kind == .notice
                        ? MessageFacts.senderEntity(named: allowed?.name ?? message.handle)
                        : house)
                let told = MessageTold(
                    rowID: message.rowID, person: subject, kind: kind,
                    sender: person == nil ? allowed?.name : nil,
                    what: reading.what, when: reading.when, said: message.date,
                    until: MessageFacts.until(
                        kind, when: reading.when, said: message.date, zone: zone))
                state.told.append(told)
                log(message, became: "\(kind.rawValue): \(told.what)", now: now)
            }
            // A number that has not texted in two weeks is no longer worth offering.
            state.skipped = state.skipped.filter {
                $0.value.lastAt > now.addingTimeInterval(-SkippedSender.remembered)
            }
            // What has run out is let go quietly: the world expired it already.
            let expired = state.told.filter { $0.until <= now }
            if !expired.isEmpty {
                await ledger.forget(Set(expired.map(\.item)))
                state.told.removeAll { $0.until <= now }
            }
            var wanted: [String: FactLedger.Wanted] = [:]
            for told in state.told {
                wanted[told.item] = MessageFacts.wanted(told, house: house, now: now, zone: zone)
            }
            let cast = await ledger.reconcile(wanted, now: now, cast: cast)
            if state.lastRowID == nil { state.lastRowID = 0 }
            save()
            Self.log.notice(
                "Messages: done - \(read) read, \(self.state.told.count) in force, \(cast) fact\(cast == 1 ? "" : "s") cast"
            )
            span.attributes["messages.read"] = read
            span.attributes["messages.in_force"] = state.told.count
            span.attributes["messages.cast"] = cast
            let note =
                messages.isEmpty
                ? "nothing new" : "\(messages.count) new, \(read) from people April knows"
            status = SourceStatus(
                state: .on, lastRunAt: now,
                note: cast > 0 ? "\(note); \(cast) fact\(cast == 1 ? "" : "s") cast" : note)
        } catch {
            span.recordError(error)
            Self.log.error("Messages: \("\(error)", privacy: .public)")
            status = SourceStatus(state: .degraded("\(error)"), lastRunAt: now)
        }
        publish()
    }

    /// "Jesse", from `person:jesse`; the sender's own name ("FedEx") for an allowed number.
    private static func name(of person: EntityID?, allowed: TextSender?) -> String {
        guard let person else { return allowed?.name ?? "someone" }
        return person.rawValue.split(separator: ":").last.map { String($0).capitalized }
            ?? "someone"
    }

    /// One line per text read, on this Mac: when, from which handle, what it became. Never
    /// the words.
    private func log(_ message: TextMessage, became: String, now: Date) {
        let line = "\(WorldJSON.timestamp(message.date)) \(message.handle) → \(became)\n"
        if let handle = try? FileHandle(forWritingTo: logFile) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: logFile)
        }
    }

    private func save() {
        try? WorldJSON.makeEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    private func publish() {
        for observer in observers.values { observer.yield(status) }
    }
}
