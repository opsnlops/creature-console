import Common
import OSLog
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS) || os(macOS)

    /// What a request's download produced. Renditions (MP3, Ogg, mono WAV) are small enough to
    /// arrive in memory; an original multichannel WAV can be hundreds of MB, so it arrives as a
    /// file already on disk and is never read into memory.
    enum ShareableAudioPayload: Sendable {
        case inMemory(CreatureServerClient.ShareableSound)
        case onDisk(CreatureServerClient.DownloadedSoundFile)
    }

    /// Anything the server can hand us as one shareable audio file: a sound's MP3
    /// rendition, a whole streamed exchange, an animation's WAV, whatever comes next. The
    /// request knows how to download itself and what content type the save panel should offer.
    protocol ShareableAudioRequest: Equatable, Sendable {
        var contentType: UTType { get }
        /// The save panel's default name, when the request knows a better one than the server's.
        var preferredFilename: String? { get }
        func download(using server: CreatureServerClient) async -> Result<
            ShareableAudioPayload, ServerError
        >
    }

    extension ShareableAudioRequest {
        var preferredFilename: String? { nil }
    }

    /// Downloaded audio waiting in a temporary file for the save panel. Exported as a file
    /// (`SentTransferredFile`), so the system copies it on disk: a `FileDocument` would read
    /// the whole file into memory first, which a 17-channel WAV can't afford.
    struct ExportableAudioFile: Transferable {
        let fileURL: URL
        let contentType: UTType

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(exportedContentType: .wav) { SentTransferredFile($0.fileURL) }
                .exportingCondition { $0.contentType == .wav }
            FileRepresentation(exportedContentType: .mp3) { SentTransferredFile($0.fileURL) }
                .exportingCondition { $0.contentType == .mp3 }
            FileRepresentation(exportedContentType: .oggAudio) {
                SentTransferredFile($0.fileURL)
            }
            .exportingCondition { $0.contentType == .oggAudio }
        }

        /// Puts a download in a temporary file of its own, named with the content type's
        /// extension. An on-disk download is renamed in place (same volume, so no copy).
        static func make(from payload: ShareableAudioPayload, contentType: UTType) throws -> Self {
            let fileExtension = contentType.preferredFilenameExtension ?? "audio"
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("creature-audio-export-\(UUID().uuidString)")
                .appendingPathExtension(fileExtension)
            switch payload {
            case .inMemory(let sound):
                try sound.data.write(to: destination)
            case .onDisk(let file):
                try FileManager.default.moveItem(at: file.fileURL, to: destination)
            }
            return Self(fileURL: destination, contentType: contentType)
        }
    }

    /// The one shared implementation of the "download audio and save it" flow: download
    /// the audio from the server, then prompt to save it to disk.
    ///
    /// Attach `.shareableAudioFlow(request:)` (or the sound-specific
    /// `.shareableSoundFlow(fileName:)`) once to a *stable* ancestor view and set the
    /// binding to kick things off. (Context-menu content is transient and can't present
    /// sheets, which is why the flow lives on the ancestor and menu items just set the
    /// binding — use `ShareableSoundButton` / `ShareableAudioButton` for those.) Two flows
    /// on one screen go on different views, so their save panels don't compete.
    private struct ShareableAudioFlow<Request: ShareableAudioRequest>: ViewModifier {

        @Binding var request: Request?

        private let logger = Logger(
            subsystem: "io.opsnlops.CreatureConsole", category: "ShareableAudioFlow")
        private let server = CreatureServerClient.shared

        @State private var downloadTask: Task<Void, Never>? = nil
        @State private var exportFile: ExportableAudioFile? = nil
        @State private var exportFilename = "sound"
        @State private var showExporter = false
        @State private var errorAlert: ErrorAlert?

        func body(content: Content) -> some View {
            content
                .onChange(of: request) { _, newValue in
                    guard let newValue else { return }
                    download(newValue)
                }
                .fileExporter(
                    isPresented: $showExporter,
                    item: exportFile,
                    contentTypes: exportFile.map { [$0.contentType] } ?? [],
                    defaultFilename: exportFilename
                ) { result in
                    switch result {
                    case .success(let url):
                        logger.info("saved shareable audio to \(url.path)")
                    case .failure(let error):
                        errorAlert = ErrorAlert(
                            title: "Unable to Save Audio",
                            message: "Export failed: \(error.localizedDescription)")
                    }
                    finishExport()
                } onCancellation: {
                    finishExport()
                }
                .overlay {
                    if downloadTask != nil {
                        ProcessingOverlayView(message: "Downloading audio…", progress: nil)
                    }
                }
                .errorAlert($errorAlert) { request = nil }
                .onDisappear {
                    downloadTask?.cancel()
                }
        }

        private func download(_ audioRequest: Request) {
            guard downloadTask == nil else { return }
            downloadTask = Task {
                let result = await audioRequest.download(using: server)
                defer { downloadTask = nil }
                guard !Task.isCancelled else {
                    // The screen went away mid-download: drop the file, say nothing.
                    if case .success(.onDisk(let file)) = result {
                        try? FileManager.default.removeItem(at: file.fileURL)
                    }
                    request = nil
                    return
                }
                switch result {
                case .success(let payload):
                    do {
                        let file = try ExportableAudioFile.make(
                            from: payload, contentType: audioRequest.contentType)
                        exportFile = file
                        exportFilename =
                            audioRequest.preferredFilename ?? payload.suggestedFilename
                        showExporter = true
                    } catch {
                        if case .onDisk(let downloaded) = payload {
                            try? FileManager.default.removeItem(at: downloaded.fileURL)
                        }
                        errorAlert = ErrorAlert(
                            title: "Unable to Save Audio",
                            message:
                                "Couldn't stage the download for saving: \(error.localizedDescription)"
                        )
                    }
                case .failure(let error):
                    errorAlert = ErrorAlert(title: "Unable to Download Audio", error: error)
                }
            }
        }

        /// The save panel is done (saved, failed or cancelled): the temporary copy goes.
        private func finishExport() {
            if let exportFile {
                try? FileManager.default.removeItem(at: exportFile.fileURL)
            }
            exportFile = nil
            request = nil
        }
    }

    extension ShareableAudioPayload {
        /// The server's name for the file, used when the request has no better one.
        var suggestedFilename: String {
            switch self {
            case .inMemory(let sound): sound.suggestedFilename
            case .onDisk(let file): file.suggestedFilename
            }
        }
    }

    extension View {
        /// Hosts a shareable-audio download/save flow. Setting the binding to a request
        /// downloads it and presents a save panel.
        func shareableAudioFlow<Request: ShareableAudioRequest>(
            request: Binding<Request?>
        ) -> some View {
            modifier(ShareableAudioFlow(request: request))
        }

        /// Hosts the shareable-sound download/save flow. Setting the binding to a sound
        /// file name downloads its MP3 rendition and presents a save panel. (The GUI
        /// shares MP3 — plays natively in AVFoundation and Slack; the Ogg/Opus rendition
        /// is CLI-only now.)
        func shareableSoundFlow(fileName: Binding<String?>) -> some View {
            shareableAudioFlow(
                request: Binding<SoundShareRequest?>(
                    get: {
                        fileName.wrappedValue.flatMap {
                            $0.isEmpty ? nil : SoundShareRequest(fileName: $0)
                        }
                    },
                    set: { fileName.wrappedValue = $0?.fileName }
                ))
        }
    }

    /// A stored sound's MP3 rendition, as `downloadSoundRendition` fetches it.
    struct SoundShareRequest: ShareableAudioRequest {
        let fileName: String

        var contentType: UTType { .mp3 }

        func download(using server: CreatureServerClient) async -> Result<
            ShareableAudioPayload, ServerError
        > {
            await server.downloadSoundRendition(fileName: fileName, as: .mp3)
                .map(ShareableAudioPayload.inMemory)
        }
    }

    /// An animation's audio as a WAV, for video editing: the stored multichannel original
    /// byte for byte, or the server's mono mixdown (the same mix as the MP3, lossless).
    struct AnimationWAVDownloadRequest: ShareableAudioRequest {
        enum Mix: Sendable {
            /// The 17-channel source file, exactly as the server stores it.
            case original
            /// The server's mono downmix (creature-server#287).
            case mono
        }

        let fileName: String
        let mix: Mix
        /// The animation's title, which names the saved file instead of the sound's UUID.
        let animationTitle: String

        var contentType: UTType { .wav }

        var preferredFilename: String? {
            let safeTitle =
                animationTitle
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safeTitle.isEmpty else { return nil }
            switch mix {
            case .original: return "\(safeTitle) (17 channel).wav"
            case .mono: return "\(safeTitle) (Mono).wav"
            }
        }

        func download(using server: CreatureServerClient) async -> Result<
            ShareableAudioPayload, ServerError
        > {
            switch mix {
            case .original:
                await server.downloadSoundFile(fileName: fileName)
                    .map(ShareableAudioPayload.onDisk)
            case .mono:
                await server.downloadSoundRendition(fileName: fileName, as: .wav)
                    .map(ShareableAudioPayload.inMemory)
            }
        }
    }

    /// A menu-item / button label that triggers a `shareableSoundFlow` hosted on an
    /// ancestor view. Keeps every surface's icon and behavior identical; the title is
    /// adjustable so surfaces that aren't obviously "a sound" (like an animation row)
    /// can say what's actually being shared.
    struct ShareableSoundButton: View {
        let fileName: String
        var title: String = "Generate Shareable Version…"
        @Binding var trigger: String?

        var body: some View {
            Button {
                trigger = fileName
            } label: {
                Label(title, systemImage: "square.and.arrow.up")
            }
            .disabled(fileName.isEmpty)
        }
    }

    /// The generic sibling of `ShareableSoundButton` for flows keyed by something
    /// richer than a file name (like an exchange + format). Same icon, same default
    /// title, same trigger-the-ancestor behavior.
    struct ShareableAudioButton<Request: ShareableAudioRequest>: View {
        let request: Request
        var title: String = "Generate Shareable Version…"
        @Binding var trigger: Request?

        var body: some View {
            Button {
                trigger = request
            } label: {
                Label(title, systemImage: "square.and.arrow.up")
            }
        }
    }

#else

    // tvOS has no save-to-disk story, so shared surfaces (like the ad-hoc sound and
    // exchange lists) compile against no-ops there and the feature simply doesn't appear.
    protocol ShareableAudioRequest: Equatable, Sendable {}

    extension View {
        func shareableAudioFlow<Request: ShareableAudioRequest>(
            request: Binding<Request?>
        ) -> some View {
            self
        }

        func shareableSoundFlow(fileName: Binding<String?>) -> some View {
            self
        }
    }

    struct ShareableSoundButton: View {
        let fileName: String
        var title: String = "Generate Shareable Version…"
        @Binding var trigger: String?

        var body: some View {
            EmptyView()
        }
    }

    struct ShareableAudioButton<Request: ShareableAudioRequest>: View {
        let request: Request
        var title: String = "Generate Shareable Version…"
        @Binding var trigger: Request?

        var body: some View {
            EmptyView()
        }
    }

#endif
