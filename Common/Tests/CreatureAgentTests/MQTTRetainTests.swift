import Common
import Foundation
import Testing

@testable import creature_mqtt

/// `--no-retain` reaches the broker (#352): it used to be parsed, then overwritten.
@Suite("Whether the MQTT bridge retains its messages", .timeLimit(.minutes(1)))
struct MQTTRetainTests {
    @Test(
        "Messages are retained unless --no-retain is given",
        arguments: [
            (arguments: [], retain: true),
            (arguments: ["--retain"], retain: true),
            (arguments: ["--no-retain"], retain: false),
        ] as [(arguments: [String], retain: Bool)])
    func flagIsParsed(arguments: [String], retain: Bool) throws {
        let bridge = try CreatureMQTT.Bridge.parse(arguments)
        #expect(bridge.mqttOptions.retain == retain)
    }

    @Test("Every value is published with the retain setting given", arguments: [true, false])
    func settingReachesThePublisher(retain: Bool) async throws {
        let stub = StubMQTTPublisher()
        let processor = makeMQTTProcessor(stub: stub, retainMessages: retain)
        let json = """
            {"creature_id": "mango-1", "creature_name": "Mango", "state": "running",
             "reason": "play", "timestamp": "2026-10-24T03:00:00Z"}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let activity = try decoder.decode(CreatureActivity.self, from: Data(json.utf8))

        await processor.processCreatureActivity(activity)

        // id, name, activity/state, activity/reason, activity/name and activity/timestamp.
        while await stub.publishCount < 6 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await stub.publishedMessages.allSatisfy { $0.retain == retain })
    }
}
