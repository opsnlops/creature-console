import MQTTSupport
import Testing

/// mqtt-nio finishes a shutdown on a queue of its own, and that used to abort the process.
@Suite("Shutting down the MQTT connector", .timeLimit(.minutes(1)))
struct MQTTShutdownTests {
    @Test("Shutting down finishes, though the client reports it off the actor")
    func shutdownFinishes() async {
        let connector = MQTTClientConnector(
            configuration: MQTTClientConfiguration(
                host: "127.0.0.1", port: 1, useTLS: false, username: nil, password: nil,
                clientId: "shutdown-test", keepAliveSeconds: 60,
                reconnectBackoff: MQTTReconnectBackoff(
                    initialDelaySeconds: 1, maxDelaySeconds: 1, maxFailures: 1)),
            logLevel: .critical, label: "shutdown-test")
        await connector.shutdown()
    }
}
