// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "Common",
    platforms: [
        .macOS(.v26), .iOS(.v26),
    ],
    products: [
        .library(
            name: "Common",
            targets: ["Common"]),
        .library(
            name: "PlaylistRuntime",
            targets: ["PlaylistRuntime"]),
        .library(
            name: "WorldCore",
            targets: ["WorldCore"]),
        .library(
            name: "CreatureAppSupport",
            targets: ["CreatureAppSupport"]),
        .library(
            name: "CreatureAppTelemetry",
            targets: ["CreatureAppTelemetry"]),
        .library(
            name: "FlockCommunicatorCore",
            targets: ["FlockCommunicatorCore"]),
        .library(
            name: "Observability",
            targets: ["Observability"]),
        .executable(
            name: "creature-communicator-gateway",
            targets: ["creature-communicator-gateway"]),
        .executable(
            name: "creature-house",
            targets: ["creature-house"]),
        .executable(
            name: "creature-body",
            targets: ["creature-body"]),

    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.6.4"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.6.1"),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird.git",
            exact: "2.26.0"),
        .package(
            url: "https://github.com/hummingbird-project/hummingbird-websocket.git",
            from: "2.0.0"),
        .package(url: "https://github.com/swift-server-community/mqtt-nio", from: "2.12.1"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.74.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.27.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.0.6"),
        // Temporary until a tagged Swift OTel release contains the Swift 6.3 crash fix.
        // Tracking: https://github.com/opsnlops/creature-console/issues/121
        .package(
            url: "https://github.com/swift-otel/swift-otel.git",
            revision: "1454506613248a57935c42a17beabc2a133fb934",
            traits: ["OTLPHTTP"]),
        .package(
            url: "https://github.com/swift-server/swift-service-lifecycle.git",
            from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-metrics.git", from: "2.5.0"),
        .package(url: "https://github.com/apple/swift-distributed-tracing.git", from: "1.4.0"),
        .package(url: "https://github.com/apple/swift-service-context.git", from: "1.3.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.35.0"),
        // opsnlops fork of MongoKitten 7.16.3 until the cursor-span fix lands upstream:
        // Find/Aggregate/ListIndexes/ListCollections spans were started and never ended, so
        // every MongoKitten.Find<…> span in a trace hung from a parent Honeycomb never saw.
        .package(url: "https://github.com/opsnlops/MongoKitten.git", exact: "7.16.3-opsnlops.1"),
    ],

    targets: [
        .target(
            name: "Common",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                .product(
                    name: "NIOCore",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
                .product(
                    name: "NIOPosix",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
                .product(
                    name: "NIOHTTP1",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
                .product(
                    name: "NIOWebSocket",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
                .product(
                    name: "NIOSSL",
                    package: "swift-nio-ssl",
                    condition: .when(platforms: [.linux])),
            ],
            exclude: ["README.md"]),

        .target(
            name: "MQTTSupport",
            dependencies: [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "MQTTNIO", package: "mqtt-nio"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ]),

        .target(
            name: "PlaylistRuntime",
            dependencies: [
                "Common",
                .product(name: "Logging", package: "swift-log"),
            ]),

        .target(
            name: "WorldCore",
            dependencies: [
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                // Tracing's async span helpers expose ServiceContext through default
                // arguments. Keep this explicit so Xcode links the package product
                // correctly when WorldCore is consumed by an app target.
                .product(name: "ServiceContextModule", package: "swift-service-context"),
            ]),

        // Shared Apple-app infrastructure and visual language for Creature Console,
        // Flock Communicator, and Creature Scribe. Product-specific state remains in
        // each app target.
        .target(
            name: "CreatureAppSupport",
            dependencies: [
                "FlockCommunicatorCore", "Common", "WorldCore",
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ]),

        // Telemetry for the GUI apps (Console, Creature TV, Information Bridge): the exporter in
        // Settings, the family's Honeycomb key from the Keychain (#328). Apple-only, so the
        // Keychain stays out of Observability, which the Linux services share.
        .target(
            name: "CreatureAppTelemetry",
            dependencies: [
                "CreatureAppSupport",
                "Observability",
                .product(name: "Logging", package: "swift-log"),
            ]),

        // Transport-neutral state shared by the Beaky apps and the isolated Linux gateway.
        // The gateway owns live leases; Creature World remains the authoritative simulator.
        .target(
            name: "FlockCommunicatorCore",
            dependencies: ["WorldCore"]),

        .target(
            name: "CreatureCommunicatorGateway",
            dependencies: [
                "FlockCommunicatorCore",
                "WorldCore",
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ]),

        .executableTarget(
            name: "creature-communicator-gateway",
            dependencies: [
                "FlockCommunicatorCore",
                "CreatureCommunicatorGateway",
                "Observability",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "Sources/CreatureCommunicatorGatewayCommand"),

        .target(
            name: "Observability",
            dependencies: [
                .product(name: "OTel", package: "swift-otel"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Metrics", package: "swift-metrics"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ]),

        // MongoDB migration/back-fill building blocks (server-address parsing, connection
        // helper, content-reference extraction). Kept out of Common so MongoKitten doesn't
        // leak into the GUI app; the CLI commands depend on this.
        .target(
            name: "CreatureMigration",
            dependencies: [
                .product(name: "MongoKitten", package: "MongoKitten")
            ],
            path: "Sources/CreatureMigration/"),

        .executableTarget(
            name: "creature-cli",
            dependencies: [
                "Common",
                "CreatureMigration",
                "Observability",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "MongoKitten", package: "MongoKitten"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(
                    name: "NIOCore",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
                .product(
                    name: "NIOPosix",
                    package: "swift-nio",
                    condition: .when(platforms: [.linux])),
            ],
            path: "Sources/CreatureCLI/",
            exclude: ["README.md"]),

        .executableTarget(
            name: "creature-mqtt",
            dependencies: [
                "Common",
                "MQTTSupport",
                "Observability",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ],
            path: "Sources/CreatureMQTT/",
            exclude: ["README.md", "CHANGELOG.md"]),

        .executableTarget(
            name: "creature-agent",
            dependencies: [
                "Common",
                "MQTTSupport",
                "Observability",
                "WorldCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ],
            path: "Sources/CreatureAgent/"),
        .executableTarget(
            name: "creature-world",
            dependencies: [
                "Observability",
                "WorldCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Metrics", package: "swift-metrics"),
                .product(name: "MongoKitten", package: "MongoKitten"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ],
            path: "Sources/CreatureWorld/"),
        .executableTarget(
            name: "creature-house",
            dependencies: [
                "Observability",
                "WorldCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "HummingbirdWSClient", package: "hummingbird-websocket"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Metrics", package: "swift-metrics"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ],
            path: "Sources/CreatureHouse/"),
        .executableTarget(
            name: "creature-body",
            dependencies: [
                "Common",
                "Observability",
                "WorldCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ],
            path: "Sources/CreatureBody/"),
        .testTarget(
            name: "CreatureBodyTests",
            dependencies: ["creature-body", "Common", "WorldCore"]),
        .testTarget(
            name: "CreatureHouseTests",
            dependencies: [
                "creature-house",
                "WorldCore",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "ServiceLifecycleTestKit", package: "swift-service-lifecycle"),
            ]
        ),
        .testTarget(
            name: "CommonTests",
            dependencies: [
                "Common",
                "creature-cli",
                "CreatureMigration",
                .product(name: "MongoKitten", package: "MongoKitten"),
            ]
        ),
        // The test process's one tracer, shared by every test target that reads spans (#249).
        .target(
            name: "TestTracing",
            dependencies: [
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
            ],
            path: "Tests/TestTracing"),
        .testTarget(
            name: "CreatureAgentTests",
            dependencies: [
                "creature-agent",
                "TestTracing",
                "Observability",
                "creature-mqtt",
                "MQTTSupport",
                "WorldCore",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "MetricsTestKit", package: "swift-metrics"),
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
            ]
        ),
        .testTarget(
            name: "WorldCoreTests",
            dependencies: ["WorldCore"]
        ),
        .testTarget(
            name: "CreatureAppTelemetryTests",
            dependencies: ["CreatureAppTelemetry"]
        ),
        .testTarget(
            name: "CreatureAppSupportTests",
            dependencies: [
                "CreatureAppSupport",
                "TestTracing",
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
            ]
        ),
        .testTarget(
            name: "FlockCommunicatorCoreTests",
            dependencies: ["FlockCommunicatorCore", "WorldCore"]
        ),
        .testTarget(
            name: "CreatureCommunicatorGatewayTests",
            dependencies: [
                "FlockCommunicatorCore",
                "CreatureCommunicatorGateway",
                "creature-communicator-gateway",
                "WorldCore",
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]
        ),
        .testTarget(
            name: "ObservabilityTests",
            dependencies: [
                "Observability",
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
            ]
        ),
        .testTarget(
            name: "CreatureWorldTests",
            dependencies: [
                "creature-world",
                "TestTracing",
                "Observability",
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "Instrumentation", package: "swift-distributed-tracing"),
                .product(name: "InMemoryTracing", package: "swift-distributed-tracing"),
                .product(name: "Tracing", package: "swift-distributed-tracing"),
                .product(name: "MongoCore", package: "MongoKitten"),
                .product(name: "MongoKitten", package: "MongoKitten"),
            ]
        ),
    ]
)

#if os(Linux)
    // PlaylistRuntime uses Apple's Combine framework and is only consumed by Apple-platform apps.
    // Omitting it on Linux keeps server-only builds and tests from requiring an unavailable module.
    package.products.removeAll { $0.name == "PlaylistRuntime" }
    package.targets.removeAll { $0.name == "PlaylistRuntime" }
    package.products.removeAll {
        $0.name == "CreatureAppSupport" || $0.name == "CreatureAppTelemetry"
    }
    package.targets.removeAll {
        [
            "CreatureAppSupport", "CreatureAppSupportTests", "CreatureAppTelemetry",
            "CreatureAppTelemetryTests",
        ].contains($0.name)
    }
#endif
