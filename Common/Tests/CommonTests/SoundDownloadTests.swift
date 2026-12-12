import Foundation
import Testing

@testable import Common

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite("Sound downloads (original file and mono WAV rendition)")
struct SoundDownloadTests {

    /// Plays one canned response through either loader, and remembers what was asked for.
    actor StubServer {
        private(set) var requestedURLs: [URL] = []
        private(set) var servedFiles: [URL] = []
        private let statusCode: Int
        private let body: Data
        private let headers: [String: String]

        init(statusCode: Int, body: Data, headers: [String: String] = [:]) {
            self.statusCode = statusCode
            self.body = body
            self.headers = headers
        }

        private func response(for request: URLRequest) -> HTTPURLResponse {
            requestedURLs.append(request.url!)
            return HTTPURLResponse(
                url: request.url!, statusCode: statusCode, httpVersion: nil,
                headerFields: headers)!
        }

        func loadData(_ request: URLRequest) -> (Data, URLResponse) {
            (body, response(for: request))
        }

        func loadFile(_ request: URLRequest) throws -> (URL, URLResponse) {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("sound-download-test-\(UUID().uuidString)")
            try body.write(to: file)
            servedFiles.append(file)
            return (file, response(for: request))
        }
    }

    private func makeClient(_ stub: StubServer) throws -> CreatureServerClient {
        let client = CreatureServerClient(
            httpDataLoader: { try await stub.loadData($0) },
            httpFileLoader: { try await stub.loadFile($0) })
        try client.connect(
            serverHostname: "example.test", serverPort: 443, useTLS: true,
            serverProxyHost: nil, apiKey: nil)
        return client
    }

    @Test("downloads the original file to disk by basename, named by the basename")
    func downloadsOriginalFileToDisk() async throws {
        let wav = Data("RIFF....WAVEfmt 17-channel".utf8)
        let stub = StubServer(statusCode: 200, body: wav)
        let client = try makeClient(stub)

        let result = await client.downloadSoundFile(fileName: "dialog/e7cba8df.wav")
        let downloaded = try result.get()
        defer { try? FileManager.default.removeItem(at: downloaded.fileURL) }

        #expect(try Data(contentsOf: downloaded.fileURL) == wav)
        #expect(downloaded.suggestedFilename == "e7cba8df.wav")
        // A stored `dialog/…` reference is reduced to its basename — never extra path segments.
        let requested = await stub.requestedURLs
        #expect(requested.map(\.path) == ["/api/v1/sound/e7cba8df.wav"])
    }

    @Test("honors the server's Content-Disposition filename")
    func honorsContentDisposition() async throws {
        let stub = StubServer(
            statusCode: 200, body: Data("RIFF".utf8),
            headers: ["Content-Disposition": "attachment; filename=\"Beaky Says Hi.wav\""])
        let client = try makeClient(stub)

        let downloaded = try await client.downloadSoundFile(fileName: "e7cba8df.wav").get()
        defer { try? FileManager.default.removeItem(at: downloaded.fileURL) }

        #expect(downloaded.suggestedFilename == "Beaky Says Hi.wav")
    }

    @Test("a 404 carries the server's message and leaves no temporary file behind")
    func notFoundCarriesServerMessageAndCleansUp() async throws {
        let status = Data(
            #"{"status":"Not Found","code":404,"message":"Sound 'gone.wav' was not found"}"#
                .utf8)
        let stub = StubServer(statusCode: 404, body: status)
        let client = try makeClient(stub)

        let result = await client.downloadSoundFile(fileName: "gone.wav")

        guard case .failure(.notFound(let message)) = result else {
            Issue.record("Expected .notFound, got \(result)")
            return
        }
        #expect(message == "Sound 'gone.wav' was not found")
        let served = await stub.servedFiles
        #expect(served.count == 1)
        #expect(served.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test("a loader failure becomes a communication error")
    func loaderFailureIsCommunicationError() async throws {
        struct Offline: Error {}
        let client = CreatureServerClient(
            httpDataLoader: { _ in throw Offline() },
            httpFileLoader: { _ in throw Offline() })
        try client.connect(
            serverHostname: "example.test", serverPort: 443, useTLS: true,
            serverProxyHost: nil, apiKey: nil)

        let result = await client.downloadSoundFile(fileName: "e7cba8df.wav")

        guard case .failure(.communicationError) = result else {
            Issue.record("Expected .communicationError, got \(result)")
            return
        }
    }

    @Test("the mono WAV rendition is requested at /sound/wav/{stem}.wav")
    func monoWavRenditionRoute() async throws {
        let stub = StubServer(statusCode: 200, body: Data("RIFF mono".utf8))
        let client = try makeClient(stub)

        let shareable = try await client.downloadSoundRendition(
            fileName: "dialog/e7cba8df.wav", as: .wav
        ).get()

        #expect(shareable.data == Data("RIFF mono".utf8))
        #expect(shareable.suggestedFilename == "e7cba8df.wav")
        let requested = await stub.requestedURLs
        #expect(requested.map(\.path) == ["/api/v1/sound/wav/e7cba8df.wav"])
    }
}
