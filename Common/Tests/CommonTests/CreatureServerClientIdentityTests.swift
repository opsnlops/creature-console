import Foundation
import Logging
import Testing

@testable import Common

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif


/// The REST client's log level and User-Agent are the caller's to set (#334): a level pinned at
/// `.debug` made up three quarters of creature-mqtt's Honeycomb events, and with no User-Agent
/// the server saw FoundationNetworking's curl string on Linux.
@Suite("CreatureServerClient log level and User-Agent")
struct CreatureServerClientIdentityTests {

    /// Answers every request with an empty JSON list and keeps the requests it was sent.
    actor RecordingHTTPResponder {
        private(set) var requests: [URLRequest] = []

        func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data("[]".utf8), response)
        }
    }

    private func makeClient(
        responder: RecordingHTTPResponder, proxyHost: String? = nil, apiKey: String? = nil
    ) throws -> CreatureServerClient {
        let client = CreatureServerClient(httpDataLoader: { try await responder.load($0) })
        try client.connect(
            serverHostname: "server.example.test", serverPort: 443, useTLS: true,
            serverProxyHost: proxyHost, apiKey: apiKey)
        return client
    }

    @Test("logs at info unless the caller sets a level")
    func logsAtInfoByDefault() throws {
        let client = try makeClient(responder: RecordingHTTPResponder())
        #expect(client.logLevel == .info)
        #expect(client.logger.logLevel == .info)
    }

    @Test("the caller's level reaches the logger the client logs with")
    func callerSetsTheLevel() throws {
        let client = try makeClient(responder: RecordingHTTPResponder())
        for level in [Logger.Level.trace, .debug, .warning, .critical] {
            client.logLevel = level
            #expect(client.logLevel == level)
            #expect(client.logger.logLevel == level)
        }
    }

    @Test("builds a User-Agent from the service name and version")
    func userAgentFormat() {
        #expect(
            CreatureServerClient.userAgent(service: "creature-mqtt", version: "2.113.3")
                == "creature-mqtt/2.113.3")
    }

    @Test("a REST request carries the caller's User-Agent")
    func restRequestCarriesUserAgent() async throws {
        let responder = RecordingHTTPResponder()
        let client = try makeClient(responder: responder)
        client.userAgent = "creature-mqtt/2.113.3"

        _ = await client.getAllCreatures()

        let requests = await responder.requests
        #expect(requests.count == 1)
        #expect(requests.first?.value(forHTTPHeaderField: "User-Agent") == "creature-mqtt/2.113.3")
    }

    @Test("with no User-Agent set, the client adds none of its own")
    func noUserAgentByDefault() throws {
        let client = try makeClient(responder: RecordingHTTPResponder())
        #expect(client.userAgent == nil)

        let request = client.createConfiguredURLRequest(
            for: URL(string: "https://server.example.test/api/v1/creature")!)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == nil)
    }

    @Test("the User-Agent sits alongside the proxy headers")
    func userAgentWithProxyHeaders() throws {
        let client = try makeClient(
            responder: RecordingHTTPResponder(), proxyHost: "proxy.example.test",
            apiKey: "test-key")
        client.userAgent = "creature-agent/2.113.3"

        let request = client.createConfiguredURLRequest(
            for: URL(string: "https://proxy.example.test/api/v1/creature")!)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "creature-agent/2.113.3")
        #expect(request.value(forHTTPHeaderField: "x-acw-api-key") == "test-key")
        #expect(request.value(forHTTPHeaderField: "Host") == "server.example.test:443")
    }
}
