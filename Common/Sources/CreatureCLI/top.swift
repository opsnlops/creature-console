import ArgumentParser
import Common
import Foundation
import Logging
import Observability
import ServiceLifecycle
import Tracing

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
struct CreatureCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "A utility for interacting with the Creature Server",
        discussion: "A tool for interacting and testing the Creature Server from the command line",
        version: "2.113.4",
        subcommands: [
            Animations.self, Creatures.self, Debug.self, Dialog.self, Exchanges.self,
            Fixtures.self, Metrics.self, Network.self, Playlists.self, Sounds.self, Stages.self,
            Storyboards.self, Util.self, Voice.self, Websocket.self,
        ],
        helpNames: .shortAndLong
    )
}


func formatNumber(_ number: UInt64) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    return formatter.string(from: NSNumber(value: number)) ?? ""
}

/// Creates a fully configured server object
func getServer(config: GlobalOptions) -> CreatureServerClient {

    let server = CreatureServerClient()
    server.userAgent = CreatureServerClient.userAgent(
        service: "creature-cli", version: CreatureCLI.configuration.version)
    server.serverPort = config.port
    server.serverHostname = config.host
    server.useTLS = !config.insecure
    server.serverProxyHost = config.proxyHost
    server.apiKey = config.proxyApiKey

    return server
}

/// Run a CLI operation with OTel tracing enabled.
///
/// When `OTEL_EXPORTER_OTLP_ENDPOINT` is set, this bootstraps OTel, creates a root
/// span for the command, runs the body, and ensures traces are flushed before returning.
/// When unset, the body runs directly with no overhead.
///
/// The command runs as a service inside the OTel `ServiceGroup`. When the command
/// finishes, the group begins graceful shutdown, which flushes the batch span processor.
func tracedRun(
    _ spanName: String,
    config: GlobalOptions,
    body: @escaping @Sendable () async throws -> Void
) async throws {
    // OTLP export is disabled for the CLI: swift-otel 1.4.0's batch exporters abort the
    // process with a task-allocator LIFO violation when an export races the short-lived
    // command's teardown (issue #14). Console logging still works.
    let otelServices = try bootstrapObservability(serviceName: "creature-cli", exportOTLP: false)

    if otelServices.isEmpty {
        try await body()
        return
    }

    // Wrap the CLI command as a Service so that when it completes, the
    // ServiceGroup triggers graceful shutdown and the OTel exporters flush.
    let errorBox = ErrorBox()
    let commandService = CLICommandService(
        spanName: spanName,
        body: {
            do {
                try await body()
            } catch {
                await errorBox.store(error)
            }
        })

    var serviceConfigs = otelServices.map {
        ServiceGroupConfiguration.ServiceConfiguration(service: $0)
    }
    serviceConfigs.append(
        ServiceGroupConfiguration.ServiceConfiguration(
            service: commandService,
            successTerminationBehavior: .gracefullyShutdownGroup
        )
    )

    let serviceGroup = ServiceGroup(
        configuration: .init(services: serviceConfigs, logger: Logger(label: "creature-cli.otel"))
    )
    try await serviceGroup.run()

    if let stored = await errorBox.error {
        throw stored
    }
}

/// Convenience overload that creates a `CreatureServerClient` and passes it to the body.
func tracedRun(
    _ spanName: String,
    config: GlobalOptions,
    body: @escaping @Sendable (CreatureServerClient) async throws -> Void
) async throws {
    try await tracedRun(spanName, config: config) {
        let server = getServer(config: config)
        try await body(server)
    }
}


struct TableColumn<Value> {
    let title: String
    let valueProvider: (Value) -> String
}

func printTable<Value>(_ values: [Value], columns: [TableColumn<Value>], colorCode: String? = nil) {
    guard !columns.isEmpty else { return }

    let columnWidths = columns.map { column in
        values.reduce(column.title.count) { partialResult, value in
            max(partialResult, column.valueProvider(value).count)
        }
    }

    let header = columns.enumerated().map { index, column in
        column.title.padding(toLength: columnWidths[index], withPad: " ", startingAt: 0)
    }.joined(separator: " | ")

    let prefix = colorCode.map { "\u{001B}[\($0)m" } ?? ""
    let suffix = colorCode == nil ? "" : "\u{001B}[0m"

    print("\(prefix)\(header)\(suffix)")
    print("\(prefix)\(String(repeating: "-", count: header.count))\(suffix)")

    for value in values {
        let row = columns.enumerated().map { index, column in
            column.valueProvider(value).padding(
                toLength: columnWidths[index], withPad: " ", startingAt: 0)
        }.joined(separator: " | ")
        print("\(prefix)\(row)\(suffix)")
    }
}


func urlEncode(_ string: String) -> String? {
    return string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
}

@discardableResult
func failWithMessage(_ message: String) -> ExitCode {
    if let data = "Error: \(message)\n".data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
    return .failure
}

/// Sendable container for propagating errors out of a `@Sendable` closure.
private actor ErrorBox {
    var error: (any Error)?

    func store(_ error: any Error) {
        self.error = error
    }
}

/// A one-shot Service that runs a CLI command inside a traced span, then returns
/// so the ServiceGroup can begin graceful shutdown (flushing OTel exporters).
struct CLICommandService: Service, Sendable {
    let spanName: String
    let body: @Sendable () async -> Void

    func run() async throws {
        await withSpan("cli.\(spanName)") { span in
            span.attributes["cli.command"] = spanName
            await body()
        }
    }
}
