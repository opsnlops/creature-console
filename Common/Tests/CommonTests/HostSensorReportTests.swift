import Foundation
import Testing

@testable import Common

@Suite("HostSensorReport tests")
struct HostSensorReportTests {

    /// The Rev B CM5 carrier message from creature-controller 4.9.0 (issue #312).
    private let revBMessage = """
        {
          "command": "host-sensor-report",
          "payload": {
            "creature_id": "56665920-98f7-11f1-9c92-2ccf67b00612",
            "temperatures": [
              {"name": "cpu",   "temperature_f": 112.37},
              {"name": "rp1",   "temperature_f": 131.85},
              {"name": "board", "temperature_f": 91.06}
            ],
            "power_reports": [
              {"name": "Board In",  "voltage": 24.01,  "current": 0.157, "power": 3.772},
              {"name": "CM5 5V",    "voltage": 5.122,  "current": 0.593, "power": 3.039},
              {"name": "Character", "voltage": 0.0,    "current": 0.0,   "power": 0.007},
              {"name": "PoE",       "voltage": 24.034, "current": 0.128, "power": 3.084}
            ],
            "fans": [
              {"name": "cpu", "rpm": 2850, "pwm_percent": 40.0}
            ],
            "undervoltage": false
          }
        }
        """

    @Test("decodes the Rev B carrier message through WebSocketMessageDTO")
    func decodesRevBMessage() throws {
        let message = try JSONDecoder().decode(
            WebSocketMessageDTO<HostSensorReport>.self, from: Data(revBMessage.utf8))
        #expect(message.command == "host-sensor-report")
        #expect(ServerMessageType(from: message.command) == .hostSensorReport)

        let report = message.payload
        #expect(report.creatureId == "56665920-98f7-11f1-9c92-2ccf67b00612")
        #expect(report.temperatures.map(\.name) == ["cpu", "rp1", "board"])
        #expect(report.temperatures[0].temperatureF == 112.37)
        #expect(report.temperatures[1].temperatureF == 131.85)
        #expect(report.temperatures[2].temperatureF == 91.06)
        #expect(report.powerReports.map(\.name) == ["Board In", "CM5 5V", "Character", "PoE"])
        #expect(report.powerReports[0].voltage == 24.01)
        #expect(report.powerReports[0].current == 0.157)
        #expect(report.powerReports[0].power == 3.772)
        #expect(report.fans == [HostFan(name: "cpu", rpm: 2850, pwmPercent: 40.0)])
        #expect(report.undervoltage == false)
    }

    @Test("decodes a report captured from the production server, fan switched off")
    func decodesLiveReport() throws {
        // As creature-server 3.52.1 relayed it on 2026-12-04, keys in the server's order.
        let json = """
            {"command":"host-sensor-report","payload":{"creature_id":"2e431d6e-175e-11f0-b4f3-cb1f6d25c080","fans":[{"name":"cpu","pwm_percent":0.0,"rpm":0}],"power_reports":[{"current":0.12,"name":"Board In","power":2.878304,"voltage":23.856},{"current":0.533,"name":"CM5 5V","power":2.734087,"voltage":5.127},{"current":0.0,"name":"Character","power":0.015608,"voltage":0.0},{"current":0.212,"name":"PoE","power":5.082235,"voltage":23.869}],"temperatures":[{"name":"cpu","temperature_f":117.32},{"name":"rp1","temperature_f":122.4356},{"name":"board","temperature_f":94.2116}],"undervoltage":false}}
            """
        let report = try JSONDecoder().decode(
            WebSocketMessageDTO<HostSensorReport>.self, from: Data(json.utf8)
        ).payload
        #expect(report.temperatures.count == 3)
        #expect(report.powerReports.count == 4)
        let fan = try #require(report.fans.first)
        #expect(fan.rpm == 0)
        #expect(fan.pwmPercent == 0)
        // Off, not stalled: nothing is asking it to turn.
        #expect(!fan.isStalled)
    }

    @Test("decodes a fan with no tachometer or drive level as nil, not zero")
    func decodesFanWithoutReadings() throws {
        let json = """
            {"creature_id": "abc", "temperatures": [], "power_reports": [],
             "fans": [{"name": "cpu"}]}
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        let fan = try #require(report.fans.first)
        #expect(fan.rpm == nil)
        #expect(fan.pwmPercent == nil)
        #expect(!fan.isStalled)
    }

    @Test("reads a report without fans as having none")
    func decodesMissingFansAsEmpty() throws {
        let json = """
            {"creature_id": "abc", "temperatures": [], "power_reports": []}
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        #expect(report.fans.isEmpty)
    }

    @Test("a fan is stalled only when driven with its tachometer reading zero")
    func fanStall() {
        #expect(HostFan(name: "cpu", rpm: 0, pwmPercent: 40).isStalled)
        #expect(!HostFan(name: "cpu", rpm: 0, pwmPercent: 0).isStalled)
        #expect(!HostFan(name: "cpu", rpm: 2850, pwmPercent: 40).isStalled)
        #expect(!HostFan(name: "cpu", rpm: nil, pwmPercent: 40).isStalled)
        #expect(!HostFan(name: "cpu", rpm: 0, pwmPercent: nil).isStalled)
    }

    @Test("decodes a Pi 4 report: one temperature, no power channels")
    func decodesPi4Report() throws {
        let json = """
            {
              "creature_id": "abc",
              "temperatures": [{"name": "cpu", "temperature_f": 140.0}],
              "power_reports": [],
              "undervoltage": true
            }
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        #expect(report.temperatures == [HostTemperature(name: "cpu", temperatureF: 140.0)])
        #expect(report.powerReports.isEmpty)
        #expect(report.undervoltage == true)
    }

    @Test("decodes empty arrays and a missing undervoltage as nil, not false")
    func decodesEmptyAndMissingUndervoltage() throws {
        let json = """
            {"creature_id": "abc", "temperatures": [], "power_reports": []}
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        #expect(report.temperatures.isEmpty)
        #expect(report.powerReports.isEmpty)
        #expect(report.undervoltage == nil)
    }

    @Test("stamps the arrival time when the payload has no timestamp")
    func stampsArrivalTime() throws {
        let before = Date.now
        let json = """
            {"creature_id": "abc", "temperatures": [], "power_reports": []}
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        #expect(report.timestamp >= before)
        #expect(report.timestamp <= .now)
    }

    @Test("fails when a required array is missing")
    func failsOnMissingArrays() {
        let json = """
            {"creature_id": "abc", "temperatures": []}
            """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        }
    }

    @Test("encodes snake_case keys and omits undervoltage when unknown")
    func encodesSnakeCase() throws {
        let report = HostSensorReport(
            creatureId: "abc", temperatures: [HostTemperature(name: "cpu", temperatureF: 100)],
            powerReports: [], undervoltage: nil)
        let data = try JSONEncoder().encode(report)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["creature_id"] as? String == "abc")
        #expect(object["power_reports"] != nil)
        #expect(object["undervoltage"] == nil)
        #expect((object["fans"] as? [Any])?.isEmpty == true)
        let temperatures = try #require(object["temperatures"] as? [[String: Any]])
        #expect(temperatures.first?["temperature_f"] as? Double == 100)
    }

    @Test("round-trips through encode and decode, keeping its timestamp")
    func roundTrips() throws {
        let original = HostSensorReport.mock()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            HostSensorReport.self, from: try encoder.encode(original))
        #expect(decoded.creatureId == original.creatureId)
        #expect(decoded.temperatures == original.temperatures)
        #expect(decoded.powerReports == original.powerReports)
        #expect(decoded.fans == original.fans)
        #expect(decoded.undervoltage == original.undervoltage)
        // ISO 8601 drops sub-second precision.
        #expect(abs(decoded.timestamp.timeIntervalSince(original.timestamp)) < 1)
    }

    @Test("handles unicode sensor names")
    func handlesUnicodeNames() throws {
        let json = """
            {"creature_id": "abc",
             "temperatures": [{"name": "Gehäuse 🌡️", "temperature_f": 80.5}],
             "power_reports": []}
            """
        let report = try JSONDecoder().decode(HostSensorReport.self, from: Data(json.utf8))
        #expect(report.temperatures.first?.name == "Gehäuse 🌡️")
        #expect(report.temperatures.first?.id == "Gehäuse 🌡️")
    }

    @Test("equal reports hash alike, different readings don't compare equal")
    func equalityAndHashing() {
        let date = Date(timeIntervalSince1970: 1_000)
        let a = HostSensorReport(
            creatureId: "abc", temperatures: [HostTemperature(name: "cpu", temperatureF: 100)],
            powerReports: [], undervoltage: false, timestamp: date)
        let b = HostSensorReport(
            creatureId: "abc", temperatures: [HostTemperature(name: "cpu", temperatureF: 100)],
            powerReports: [], undervoltage: false, timestamp: date)
        let c = HostSensorReport(
            creatureId: "abc", temperatures: [HostTemperature(name: "cpu", temperatureF: 101)],
            powerReports: [], undervoltage: false, timestamp: date)
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(a != c)
    }
}
