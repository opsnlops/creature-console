import ArgumentParser
import Common
import Foundation
import Logging
import Observability
import ServiceLifecycle

extension CreatureMQTT {

    struct Bridge: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Bridge websocket events to MQTT topics",
            discussion:
                "Connects to the Creature websocket and republishes incoming messages to MQTT for Home Assistant consumption."
        )

        @Option(
            name: [.customShort("H"), .customLong("hide")],
            parsing: .upToNextOption,
            help: ArgumentHelp(
                "Hide specific message types (repeatable). Options: \(MQTTMessageProcessor.MessageType.helpText)",
                valueName: "type"
            )
        )
        var hide: [MQTTMessageProcessor.MessageType] = []

        @Option(
            name: [.customShort("O"), .customLong("only")],
            parsing: .upToNextOption,
            help: ArgumentHelp(
                "Publish only the specified message types (repeatable). Options: \(MQTTMessageProcessor.MessageType.helpText)",
                valueName: "type"
            )
        )
        var only: [MQTTMessageProcessor.MessageType] = []

        @Option(
            name: .long,
            help: "How many seconds to keep the bridge running (0 means run until cancelled)")
        var seconds: UInt32 = 0

        @Option(
            name: .long,
            help: "Log level (trace, debug, info, notice, warning, error, critical)")
        var logLevel: LogLevelOption = .info

        @Flag(
            name: [.customShort("d"), .long],
            help: "Enable debug logging (overrides --log-level)")
        var debug: Bool = false

        @OptionGroup()
        var globalOptions: GlobalOptions

        @OptionGroup()
        var mqttOptions: MQTTOptions

        mutating func run() async throws {
            let otelServices = try bootstrapObservability(
                serviceName: "creature-mqtt", serviceVersion: CreatureMQTT.configuration.version)

            mqttOptions.retain = true
            let loggerLevel = debug ? Logger.Level.debug : logLevel.level

            let mqttManager = MQTTClientManager(options: mqttOptions, logLevel: loggerLevel)

            let server = getServer(config: globalOptions, logLevel: loggerLevel)
            let resolver = CreatureNameResolver(
                initialNames: await preloadCreatureNames(from: server))
            var namesLogger = Logger(label: "io.opsnlops.creature-mqtt.animation-names")
            namesLogger.logLevel = loggerLevel
            let listAnimationNames:
                @Sendable (AnimationNameResolver.Source) async -> [AnimationIdentifier: String]? =
                    { [namesLogger] source in
                        await animationNames(source, from: server, logger: namesLogger)
                    }
            let animationResolver = AnimationNameResolver()
            for source in AnimationNameResolver.Source.allCases {
                await animationResolver.refresh(source) { await listAnimationNames(source) }
            }
            let fetcher: @Sendable (CreatureIdentifier) async -> String? = { id in
                let result = try? await server.getCreature(creatureId: id)
                switch result {
                case .success(let creature):
                    return creature.name
                case .failure, .none:
                    return nil
                }
            }
            // A bird's spoken line is an ad-hoc animation, kept apart from the stored ones and
            // served at its own path: asking the stored path for it was a 404 every time a bird
            // spoke, and the name stayed "-unknown-" (#267). The activity's reason says which
            // to ask first; the other is asked when the first has none.
            let fetchAnimationName:
                @Sendable (AnimationIdentifier, ActivityReason?) async -> AnimationNameResolver
                    .Found? = { id, reason in
                        let spoken = reason == .adHoc || reason == .streaming
                        let order: [AnimationNameResolver.Source] =
                            spoken ? [.adHoc, .stored] : [.stored, .adHoc]
                        for source in order {
                            if let title = await animationTitle(id, in: source, from: server) {
                                return AnimationNameResolver.Found(name: title, source: source)
                            }
                        }
                        return nil
                    }

            let hiddenTypes = Set(hide)
            let allowedTypes = only.isEmpty ? nil : Set(only)

            let processor = MQTTMessageProcessor(
                mqttClient: mqttManager,
                hiddenTypes: hiddenTypes,
                allowedTypes: allowedTypes,
                logLevel: loggerLevel,
                nameResolver: resolver,
                fetchCreatureName: fetcher,
                animationNameResolver: animationResolver,
                fetchAnimationName: fetchAnimationName,
                listAnimationNames: listAnimationNames,
                retainMessages: mqttOptions.retain
            )

            let bridgeService = BridgeService(
                server: server,
                processor: processor,
                mqttManager: mqttManager,
                mqttHost: mqttOptions.mqttHost,
                mqttPort: mqttOptions.mqttPort,
                seconds: seconds
            )

            let serviceGroup = ServiceGroup(
                services: otelServices + [bridgeService],
                gracefulShutdownSignals: [.sigterm],
                cancellationSignals: [.sigint],
                logger: Logger(label: "creature-mqtt")
            )
            try await serviceGroup.run()
        }
    }
}

struct BridgeService: Service {
    let server: CreatureServerClient
    let processor: MQTTMessageProcessor
    let mqttManager: MQTTClientManager
    let mqttHost: String
    let mqttPort: Int
    let seconds: UInt32

    func run() async throws {
        await server.connectWebsocket(processor: processor)
        print(
            "Connected to websocket at \(server.serverHostname), publishing to MQTT \(mqttHost):\(mqttPort)"
        )

        if seconds == 0 {
            try await gracefulShutdown()
        } else {
            try await Task.sleep(for: .seconds(Int(seconds)))
        }

        _ = await server.disconnectWebsocket()
        await mqttManager.shutdown()
    }
}

private func preloadCreatureNames(from server: CreatureServerClient) async -> [CreatureIdentifier:
    String]
{
    let result = await server.getAllCreatures()
    switch result {
    case .success(let creatures):
        return Dictionary(
            creatures.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    case .failure:
        return [:]
    }
}

/// One list of animation names: the stored animations or the ad-hoc ones (#333). `nil` when the
/// server could not be asked, so the names already known are kept.
private func animationNames(
    _ source: AnimationNameResolver.Source, from server: CreatureServerClient, logger: Logger
) async -> [AnimationIdentifier: String]? {
    let named: Result<[(AnimationIdentifier, String)], ServerError>
    switch source {
    case .stored:
        named = await server.listAnimations().map { $0.map { ($0.id, $0.title) } }
    case .adHoc:
        named = await server.listAdHocAnimations().map { $0.map { ($0.id, $0.metadata.title) } }
    }
    switch named {
    case .success(let pairs):
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    case .failure(let error):
        logger.warning(
            "Could not list animation names; keeping the ones already known",
            metadata: [
                "animation.list": "\(source.label)",
                "error.message": "\(ServerError.detailedMessage(from: error))",
            ])
        return nil
    }
}

/// One animation's title, asked of the list it may be in. `nil` when that list does not have
/// it, so the other may be asked.
private func animationTitle(
    _ id: AnimationIdentifier, in source: AnimationNameResolver.Source,
    from server: CreatureServerClient
) async -> String? {
    switch source {
    case .stored:
        try? await server.getAnimation(animationId: id).get().metadata.title
    case .adHoc:
        try? await server.getAdHocAnimation(animationId: id).get().metadata.title
    }
}

enum LogLevelOption: String, ExpressibleByArgument {
    case trace, debug, info, notice, warning, error, critical

    var level: Logger.Level {
        switch self {
        case .trace:
            return .trace
        case .debug:
            return .debug
        case .info:
            return .info
        case .notice:
            return .notice
        case .warning:
            return .warning
        case .error:
            return .error
        case .critical:
            return .critical
        }
    }
}
