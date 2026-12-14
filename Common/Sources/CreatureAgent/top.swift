import ArgumentParser
import Common
import Foundation
import Logging

struct GlobalOptions: ParsableArguments {
    @Option(help: "The port to connect to")
    var port: Int = 443

    @Option(help: "The server name to connect to")
    var host: String = {
        #if DEBUG
            return "server.dev.chirpchirp.dev"
        #else
            return "server.prod.chirpchirp.dev"
        #endif
    }()

    @Flag(help: "Don't use TLS")
    var insecure: Bool = false

    @Option(help: "The proxy host to use (optional)")
    var proxyHost: String?

    @Option(help: "The API key for proxy authentication (optional)")
    var proxyApiKey: String?
}


@main
struct CreatureAgent: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Beaky's mind: answer April in Creature World, or react to MQTT events",
        discussion:
            "In world mode (mode: world), follows Creature World's conversation and answers April through the world's delivery router using the local model. In MQTT mode, consumes MQTT topics and uses an LLM backend (OpenAI or local) to generate ad-hoc speech animations on the Creature server.",
        version: "2.113.3",
        subcommands: [Run.self, ProbeCache.self, ProbeBatch.self],
        defaultSubcommand: Run.self,
        helpNames: .shortAndLong
    )
}


/// Creates a fully configured server object, logging at `logLevel` - the level this program
/// was started with, since what the client logs is exported to Honeycomb.
func getServer(config: GlobalOptions, logLevel: Logger.Level) -> CreatureServerClient {

    let server = CreatureServerClient()
    server.logLevel = logLevel
    server.userAgent = CreatureServerClient.userAgent(
        service: "creature-agent", version: CreatureAgent.configuration.version)
    server.serverPort = config.port
    server.serverHostname = config.host
    server.useTLS = !config.insecure
    server.serverProxyHost = config.proxyHost
    server.apiKey = config.proxyApiKey

    return server
}
