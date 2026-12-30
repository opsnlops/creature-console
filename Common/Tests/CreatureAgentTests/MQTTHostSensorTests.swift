import Common
import Foundation
import Testing

@testable import creature_mqtt

/// The host computer's sensors on MQTT (#312): the CM5 carrier's temperatures, fan and power.
@Suite("The host computer's sensors on MQTT", .timeLimit(.minutes(1)))
struct MQTTHostSensorTests {
    private static let creatureID = "2e431d6e-175e-11f0-b4f3-cb1f6d25c080"

    /// Publishes `payload` and returns what went out by topic, once `count` values have.
    private func published(_ payload: String, count: Int) async throws -> [String: String] {
        let stub = StubMQTTPublisher()
        let processor = makeMQTTProcessor(
            stub: stub, nameResolver: CreatureNameResolver(initialNames: [Self.creatureID: "Mango"])
        )
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(payload.utf8))
        await processor.processHostSensorReport(report)
        while await stub.publishCount < count {
            try await Task.sleep(for: .milliseconds(5))
        }
        return Dictionary(
            await stub.publishedMessages.map { ($0.components.joined(separator: "/"), $0.value) },
            uniquingKeysWith: { _, last in last })
    }

    @Test("A CM5 carrier's report is published in full")
    func carrierReport() async throws {
        // As creature-server 3.52.1 relayed it on 2026-12-04, with the fan turning.
        let topics = try await published(
            """
            {"creature_id":"\(Self.creatureID)","fans":[{"name":"cpu","pwm_percent":40.0,"rpm":2850}],"power_reports":[{"current":0.12,"name":"Board In","power":2.878304,"voltage":23.856},{"current":0.533,"name":"CM5 5V","power":2.734087,"voltage":5.127},{"current":0.0,"name":"Character","power":0.015608,"voltage":0.0},{"current":0.212,"name":"PoE","power":5.082235,"voltage":23.869}],"temperatures":[{"name":"cpu","temperature_f":117.32},{"name":"rp1","temperature_f":122.4356},{"name":"board","temperature_f":94.2116}],"undervoltage":false}
            """, count: 21)

        // id, name and timestamp, then 3 temperatures, 4 rails of 3, 2 for the fan, undervoltage.
        #expect(topics.count == 21)
        #expect(topics["mango/id"] == Self.creatureID)
        let host = "mango/sensors/host"
        #expect(topics["\(host)/timestamp"] != nil)
        #expect(topics["\(host)/temperatures/cpu/temperature_f"] == "117.32")
        #expect(topics["\(host)/temperatures/rp1/temperature_f"] == "122.4356")
        #expect(topics["\(host)/temperatures/board/temperature_f"] == "94.2116")
        #expect(topics["\(host)/fans/cpu/rpm"] == "2850")
        #expect(topics["\(host)/fans/cpu/pwm_percent"] == "40.0")
        #expect(topics["\(host)/power/board-in/voltage"] == "23.856")
        #expect(topics["\(host)/power/cm5-5v/current"] == "0.533")
        #expect(topics["\(host)/power/character/power"] == "0.015608")
        #expect(topics["\(host)/power/poe/voltage"] == "23.869")
        #expect(topics["\(host)/undervoltage"] == "false")
    }

    @Test("A reading the host doesn't have is left out, not published as zero")
    func missingReadings() async throws {
        let topics = try await published(
            """
            {"creature_id":"\(Self.creatureID)","fans":[{"name":"cpu"}],"power_reports":[],"temperatures":[{"name":"cpu","temperature_f":140.0}]}
            """, count: 4)
        #expect(
            Set(topics.keys) == [
                "mango/id", "mango/name", "mango/sensors/host/timestamp",
                "mango/sensors/host/temperatures/cpu/temperature_f",
            ])
    }

    @Test("Host sensors can be hidden")
    func hidden() async {
        let stub = StubMQTTPublisher()
        let processor = makeMQTTProcessor(stub: stub, hiddenTypes: [.hostSensors])
        await processor.processHostSensorReport(.mock())
        #expect(await stub.publishCount == 0)
    }

    @Test(
        "Sensor names become one topic level each",
        arguments: [("CM5 5V", "cm5-5v"), ("PoE", "poe"), ("a/b", "a-b"), ("+5V #1", "5v-1")])
    func slugs(name: String, slug: String) {
        #expect(name.topicSlug == slug)
    }
}
