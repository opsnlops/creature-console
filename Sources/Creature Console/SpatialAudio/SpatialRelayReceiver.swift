#if os(macOS) || os(iOS) || os(tvOS)
    import Common
    import Foundation
    import Network

    /// TCP client for the CLI's live-audio relay (`creature-cli network rtp-listen`): connect,
    /// send the JSON hello naming the dialog channels we want, then turn the framed stream back
    /// into the same `SpatialReceivedPacket` values the multicast receiver produces. The
    /// pipeline downstream is identical — the relay is transparent by design.
    final class SpatialRelayReceiver: @unchecked Sendable {
        private let queue = DispatchQueue(
            label: "io.opsnlops.CreatureConsole.SpatialRelayReceiver"
        )
        private var connection: NWConnection?
        private var parser = RTPRemoteStream.Parser()
        private var reconnectTimer: DispatchSourceTimer?
        private var hasConnected = false
        private var failedAttempts = 0

        /// The first connection fails fast through `onError`, since that usually means a wrong
        /// address. After that a lost relay is retried until `stop()`, reported by `onLinkChange`.
        func start(
            host: String,
            port: UInt16,
            channels: Set<Int>,
            onPacket: @escaping @Sendable (SpatialReceivedPacket) -> Void,
            onLinkChange: @escaping @Sendable (Bool) -> Void,
            onError: @escaping @Sendable (String) -> Void
        ) {
            stop()

            guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
                onError("Invalid relay port \(port).")
                return
            }
            let session = Session(
                endpoint: .hostPort(host: NWEndpoint.Host(host), port: endpointPort),
                channels: channels,
                onPacket: onPacket,
                onLinkChange: onLinkChange,
                onError: onError
            )
            queue.sync { connect(session) }
        }

        func stop() {
            queue.sync {
                reconnectTimer?.cancel()
                reconnectTimer = nil
                connection?.cancel()
                connection = nil
                hasConnected = false
                failedAttempts = 0
            }
        }

        static func reconnectDelay(afterFailures failures: Int) -> TimeInterval {
            min(0.5 * pow(2, Double(max(failures, 0))), 5)
        }

        private struct Session: Sendable {
            let endpoint: NWEndpoint
            let channels: Set<Int>
            let onPacket: @Sendable (SpatialReceivedPacket) -> Void
            let onLinkChange: @Sendable (Bool) -> Void
            let onError: @Sendable (String) -> Void
        }

        private static var parameters: NWParameters {
            // The relay only talks while the birds do, so silence is normal and only keepalive
            // can tell it from a VPN tunnel that has gone away.
            let tcp = NWProtocolTCP.Options()
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.keepaliveInterval = 2
            tcp.keepaliveCount = 3
            tcp.connectionTimeout = 10
            tcp.noDelay = true
            return NWParameters(tls: nil, tcp: tcp)
        }

        private func connect(_ session: Session) {
            parser = RTPRemoteStream.Parser()
            let connection = NWConnection(to: session.endpoint, using: Self.parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.connection === connection else {
                    return
                }
                switch state {
                case .ready:
                    hasConnected = true
                    session.onLinkChange(true)
                    sendHello(
                        channels: session.channels, over: connection, onError: session.onError)
                    receiveLoop(on: connection, session: session)
                case .failed(let error):
                    lost(
                        connection, session: session,
                        reason: "Relay connection failed: \(error.localizedDescription)")
                case .waiting(let error):
                    lost(
                        connection, session: session,
                        reason: "Relay unreachable: \(error.localizedDescription)")
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        private func lost(_ connection: NWConnection, session: Session, reason: String) {
            guard self.connection === connection else {
                return
            }
            connection.cancel()
            self.connection = nil
            guard hasConnected else {
                session.onError(reason)
                return
            }

            session.onLinkChange(false)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(
                deadline: .now() + Self.reconnectDelay(afterFailures: failedAttempts))
            timer.setEventHandler { [weak self] in
                self?.reconnectTimer = nil
                self?.connect(session)
            }
            failedAttempts += 1
            reconnectTimer = timer
            timer.resume()
        }

        private func sendHello(
            channels: Set<Int>,
            over connection: NWConnection,
            onError: @escaping @Sendable (String) -> Void
        ) {
            let hello = RTPRemoteHello(
                viewerName: "Creature Console Spatial Monitor",
                viewerVersion: appVersion(),
                channels: channels.sorted()
            )
            do {
                var message = try JSONEncoder().encode(hello)
                message.append(0x0A)
                connection.send(content: message, completion: .contentProcessed { _ in })
            } catch {
                onError("Unable to encode relay hello: \(error.localizedDescription)")
            }
        }

        private func receiveLoop(on connection: NWConnection, session: Session) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
                [weak self, weak connection] data, _, isComplete, error in
                guard let self, let connection, self.connection === connection else { return }

                if let data, !data.isEmpty {
                    failedAttempts = 0
                    let intact = self.parser.append(data) { frame in
                        session.onPacket(
                            SpatialReceivedPacket(
                                channel: frame.channel,
                                kind: frame.kind == .rtp ? .rtp : .rtcp,
                                data: frame.payload
                            ))
                    }
                    guard intact else {
                        lost(connection, session: session, reason: "Relay stream corrupted.")
                        return
                    }
                }

                if let error {
                    lost(
                        connection, session: session,
                        reason: "Relay receive failed: \(error.localizedDescription)")
                } else if isComplete {
                    lost(connection, session: session, reason: "Relay closed the connection.")
                } else {
                    receiveLoop(on: connection, session: session)
                }
            }
        }

        private func appVersion() -> String {
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        }
    }
#endif
