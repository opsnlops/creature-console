// ExportableAudioFile only exists where the save-panel flow does (iOS and macOS).
#if os(iOS) || os(macOS)

    import Foundation
    import Testing
    import UniformTypeIdentifiers

    @testable import Common
    @testable import Creature_Console

    @Suite("ExportableAudioFile (the save panel's file)")
    struct ExportableAudioFileTests {

        private func temporaryFile(_ contents: String = "RIFF") throws -> URL {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("exportable-audio-test-\(UUID().uuidString)")
            try Data(contents.utf8).write(to: url)
            return url
        }

        /// The 2.59.0 crash: without a suggested file name SwiftUI handed `nil` to
        /// `NSFileWrapper.preferredFilename` when Export was clicked, and Foundation threw.
        /// `NSItemProvider` reads the same `suggestedFileName`, so it stands in for the panel.
        @Test(
            "every audio type the panel saves carries the file name",
            arguments: [UTType.wav, .mp3, .oggAudio])
        func suggestsTheFileNameForEveryType(_ type: UTType) throws {
            let url = try temporaryFile()
            defer { try? FileManager.default.removeItem(at: url) }
            let file = ExportableAudioFile(
                fileURL: url, contentType: type, filename: "Eat a Clock (Mono).wav")

            let provider = NSItemProvider()
            provider.register(file)

            #expect(provider.suggestedName == "Eat a Clock (Mono).wav")
            #expect(provider.registeredContentTypes.contains(type))
        }

        @Test("a blank name falls back to audio.<ext>, never an empty name")
        func blankNameFallsBack() {
            #expect(ExportableAudioFile.exportName("", fileExtension: "wav") == "audio.wav")
            #expect(ExportableAudioFile.exportName("  \n", fileExtension: "mp3") == "audio.mp3")
            #expect(
                ExportableAudioFile.exportName(" Beaky.wav ", fileExtension: "wav")
                    == "Beaky.wav")
        }

        @Test("in-memory audio is written to its own temporary file with the type's extension")
        func stagesInMemoryAudio() throws {
            let data = Data("RIFF mono".utf8)
            let payload = ShareableAudioPayload.inMemory(
                CreatureServerClient.ShareableSound(data: data, suggestedFilename: "abc.wav"))

            let file = try ExportableAudioFile.make(
                from: payload, contentType: .wav, filename: "Beaky (Mono).wav")
            defer { try? FileManager.default.removeItem(at: file.fileURL) }

            #expect(try Data(contentsOf: file.fileURL) == data)
            #expect(file.fileURL.pathExtension == "wav")
            #expect(file.filename == "Beaky (Mono).wav")
        }

        @Test("an on-disk download is moved, not copied, and a blank name gets a fallback")
        func stagesOnDiskAudio() throws {
            let downloaded = try temporaryFile("RIFF 17-channel")
            let payload = ShareableAudioPayload.onDisk(
                CreatureServerClient.DownloadedSoundFile(
                    fileURL: downloaded, suggestedFilename: "abc.wav"))

            let file = try ExportableAudioFile.make(
                from: payload, contentType: .wav, filename: "")
            defer { try? FileManager.default.removeItem(at: file.fileURL) }

            #expect(!FileManager.default.fileExists(atPath: downloaded.path))
            #expect(try Data(contentsOf: file.fileURL) == Data("RIFF 17-channel".utf8))
            #expect(file.filename == "audio.wav")
        }
    }

#endif
