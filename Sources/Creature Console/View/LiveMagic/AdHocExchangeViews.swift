// AdHocExchangeViews.swift
// Streamed ad-hoc exchanges — whole conversations, one stitched file each (issue #80).

import Combine
import Common
import Foundation
import OSLog
import SwiftUI

#if os(iOS) || os(macOS)
    import UniformTypeIdentifiers
#endif

extension Notification.Name {
    /// Posted when the server invalidates the ad-hoc exchange list
    /// (`cache_type: "ad-hoc-exchange-list"`) so open exchange views can refresh.
    static let adHocExchangeListChanged = Notification.Name("AdHocExchangeListChanged")
}

/// One exchange in one audio format, for the shared "Generate Shareable Version" flow.
struct ExchangeShareRequest: Equatable, Sendable {
    let sessionId: String
    let format: ExchangeAudioFormat
}

#if os(iOS) || os(macOS)
    extension ExchangeShareRequest: ShareableAudioRequest {
        var contentType: UTType {
            switch format {
            case .mp3: .mp3
            case .ogg: .oggAudio
            case .wav: .wav
            }
        }

        func download(using server: CreatureServerClient) async -> Result<
            ShareableAudioPayload, ServerError
        > {
            await server.downloadExchangeAudio(sessionId: sessionId, format: format)
                .map(ShareableAudioPayload.inMemory)
        }
    }
#else
    extension ExchangeShareRequest: ShareableAudioRequest {}
#endif

struct AdHocExchangeListView: View {

    private let server = CreatureServerClient.shared
    private let logger = Logger(
        subsystem: "io.opsnlops.CreatureConsole", category: "AdHocExchanges")

    @State private var exchanges: [AdHocExchange] = []
    @State private var isLoading = false
    @State private var errorAlert: ErrorAlert?
    @State private var shareRequest: ExchangeShareRequest? = nil

    #if !os(tvOS)
        @AppStorage("animationFilmingCountdownSeconds") private var filmingCountdownSeconds: Int = 3
        @State private var filmingCue = FilmingCue()
        /// The exchange last played for filming, so the next take is one click ("Film Again").
        @State private var lastFilmed: AdHocExchange?
        @State private var playTask: Task<Void, Never>?
        @State private var statusBanner: String?
        /// An exchange promoted to an unsaved dialog script, open in the dialog editor (#324).
        @State private var dialogDraft: DialogScript?
    #endif

    var body: some View {
        List {
            if isLoading && exchanges.isEmpty {
                ProgressView("Loading exchanges…")
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if exchanges.isEmpty {
                ContentUnavailableView(
                    "No Exchanges",
                    systemImage: "bubble.left.and.bubble.right",
                    description:
                        Text(
                            "When creature-agent has a creature talk, each streamed conversation shows up here."
                        )
                )
            } else {
                ForEach(
                    exchanges.sorted {
                        ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
                    }
                ) { exchange in
                    #if os(tvOS)
                        AdHocExchangeRow(exchange: exchange, shareTrigger: $shareRequest)
                    #else
                        AdHocExchangeRow(
                            exchange: exchange, shareTrigger: $shareRequest,
                            filmingBusy: filmingCue.isRunning,
                            onPlayForFilming: playForFilming,
                            onExtractToDialog: extractToDialog)
                    #endif
                }
            }
        }
        .shareableAudioFlow(request: $shareRequest)
        #if os(macOS)
            .listStyle(.inset)
        #elseif os(tvOS)
            .listStyle(.plain)
        #else
            .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Exchanges")
        .toolbar {
            #if !os(tvOS)
                if let lastFilmed {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            playForFilming(lastFilmed)
                        } label: {
                            Label("Film Again", systemImage: "video.badge.checkmark")
                        }
                        .disabled(filmingCue.isRunning)
                        .help(
                            "Play \(lastFilmed.displayName)'s exchange for filming again: countdown, clap, then the birds"
                        )
                    }
                }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await load(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading)
                .help("Refresh the exchange list")
            }
        }
        .refreshable {
            await load(force: true)
        }
        .task {
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .adHocExchangeListChanged)) { _ in
            Task { await load(force: true) }
        }
        .errorAlert($errorAlert)
        #if !os(tvOS)
            .overlay {
                if let phase = filmingCue.phase {
                    FilmingCountdownOverlay(phase: phase, onCancel: filmingCue.cancel)
                    .transition(.opacity)
                }
            }
            .statusBanner($statusBanner)
            .navigationDestination(item: $dialogDraft) { draft in
                DialogScriptEditor(draft: draft)
            }
            .onDisappear {
                filmingCue.cancel()
                playTask?.cancel()
            }
        #endif
    }

    #if !os(tvOS)
        /// Film an exchange: countdown, clap, then the server replays the whole exchange on the
        /// timeline of its stitched WAV — the WAV this list downloads — so every take lines up
        /// with that one audio track in Final Cut Pro (creature-console#322).
        private func playForFilming(_ exchange: AdHocExchange) {
            lastFilmed = exchange
            filmingCue.start(
                countdownSeconds: filmingCountdownSeconds,
                onCueFailure: { message in
                    errorAlert = ErrorAlert(
                        title: "Unable to Play Alignment Sound", message: message)
                },
                action: { replay(exchange) }
            )
        }

        /// Open the exchange as an unsaved dialog script in the dialog editor (#324). The log
        /// line records how sentences became turns, so a draft with the wrong speakers or missing
        /// lines can be traced back to what the server sent.
        private func extractToDialog(_ exchange: AdHocExchange) {
            let draft = exchange.dialogScriptDraft()
            let unattributed = exchange.parts.filter { $0.creatureId == nil }.count
            let speakers = Set(draft.turns.map(\.creatureId)).count
            logger.info(
                "extracting exchange \(exchange.sessionId, privacy: .public) to a dialog: \(exchange.parts.count) sentences -> \(draft.turns.count) turns, \(speakers) speakers, \(exchange.participants.count) participants, \(unattributed) sentences without a speaker, stage \(draft.stageId?.uuidString.lowercased() ?? "none", privacy: .public)"
            )
            if exchange.participants.count > 1 && unattributed > 0 {
                logger.warning(
                    "exchange \(exchange.sessionId, privacy: .public) has \(exchange.participants.count) participants but \(unattributed) sentences without a speaker; those go to \(exchange.creatureName, privacy: .public)"
                )
            }
            dialogDraft = draft
        }

        private func replay(_ exchange: AdHocExchange) {
            playTask?.cancel()
            playTask = Task {
                let result = await server.playExchange(sessionId: exchange.sessionId)
                guard !Task.isCancelled else { return }
                switch result {
                case .success(let message):
                    statusBanner = message
                case .failure(let error):
                    errorAlert = ErrorAlert(
                        title: "Unable to Replay Exchange",
                        message: ServerError.detailedMessage(from: error))
                }
            }
        }
    #endif

    private func load(force: Bool = false) async {
        if isLoading && !force { return }
        isLoading = true
        let result = await server.listAdHocExchanges()
        isLoading = false
        switch result {
        case .success(let list):
            exchanges = list
            errorAlert = nil
        case .failure(let error):
            errorAlert = ErrorAlert(title: "Unable to Load", error: error)
        }
    }
}

private struct AdHocExchangeRow: View {
    let exchange: AdHocExchange
    @Binding var shareTrigger: ExchangeShareRequest?
    #if !os(tvOS)
        /// A filming lead-in is already counting down.
        var filmingBusy = false
        var onPlayForFilming: (AdHocExchange) -> Void = { _ in }
        var onExtractToDialog: (AdHocExchange) -> Void = { _ in }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(exchange.displayName)
                    .font(.headline)
                Label(exchange.status.displayName, systemImage: exchange.status.symbolName)
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(exchange.status.tint)
                Spacer()
                if let createdAt = exchange.createdAt {
                    adHocRelativeText(createdAt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                if exchange.durationMs > 0 {
                    Label(
                        TimeHelper.formatDuration(Double(exchange.durationMs) / 1000.0),
                        systemImage: "clock"
                    )
                    .font(.caption)
                }
                if !exchange.parts.isEmpty {
                    Label("\(exchange.parts.count) sentences", systemImage: "text.bubble")
                        .font(.caption)
                }
            }
            .foregroundStyle(.secondary)

            Text(exchange.transcript.isEmpty ? "Nothing said yet" : exchange.transcript)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(exchange.sessionId)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.vertical, 6)
        .contextMenu {
            #if !os(tvOS)
                // Streaming exchanges aren't finished yet, and failed ones rendered nothing —
                // the server refuses both, so don't offer them.
                Button {
                    onPlayForFilming(exchange)
                } label: {
                    Label("Play for Filming…", systemImage: "video")
                }
                .disabled(!exchange.status.isReplayable || filmingBusy)
                // Promote the conversation to a regular dialog: tweak the lines, pick the stage,
                // then voice and render it like any other script. A streaming exchange is still
                // growing, so wait for it to finish.
                Button {
                    onExtractToDialog(exchange)
                } label: {
                    Label("Extract to Dialog…", systemImage: "plus.bubble")
                }
                // Opening the editor leaves this list, which cancels a filming countdown — so not
                // while one is running.
                .disabled(exchange.status == .streaming || !exchange.hasSpokenText || filmingBusy)
                Divider()
            #endif
            // Audio isn't downloadable until the session finishes — the server
            // answers 409 while it's still streaming. `partial` is fine: whatever
            // sentences rendered are in the stitched file.
            ShareableAudioButton(
                request: ExchangeShareRequest(sessionId: exchange.sessionId, format: .mp3),
                trigger: $shareTrigger
            )
            .disabled(exchange.status == .streaming)
            ShareableAudioButton(
                request: ExchangeShareRequest(sessionId: exchange.sessionId, format: .ogg),
                title: "Generate Ogg/Opus Version…",
                trigger: $shareTrigger
            )
            .disabled(exchange.status == .streaming)
            ShareableAudioButton(
                request: ExchangeShareRequest(sessionId: exchange.sessionId, format: .wav),
                title: "Download Stitched WAV…",
                trigger: $shareTrigger
            )
            .disabled(exchange.status == .streaming)
            Button {
                Pasteboard.copy(exchange.sessionId)
            } label: {
                Label("Copy Session ID", systemImage: "doc.on.doc")
            }
            Button {
                Pasteboard.copy(exchange.transcript)
            } label: {
                Label("Copy Transcript", systemImage: "text.alignleft")
            }
            .disabled(exchange.transcript.isEmpty)
        }
    }
}

extension AdHocExchange {
    /// Who's talking, for headings and help text.
    fileprivate var displayName: String {
        creatureName.isEmpty ? "Unknown Creature" : creatureName
    }
}

extension ExchangeStatus {
    /// Finished with something rendered — the server can replay it.
    fileprivate var isReplayable: Bool {
        switch self {
        case .ready, .partial, .unknown: true
        case .streaming, .failed: false
        }
    }

    fileprivate var symbolName: String {
        switch self {
        case .streaming: "dot.radiowaves.left.and.right"
        case .ready: "checkmark.circle.fill"
        case .partial: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    fileprivate var tint: Color {
        switch self {
        case .streaming: .blue
        case .ready: .green
        case .partial: .orange
        case .failed: .red
        case .unknown: .secondary
        }
    }

    fileprivate var displayName: String {
        rawValue.capitalized
    }
}
