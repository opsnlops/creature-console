import Foundation

/// One temperature reading from the computer a creature's controller runs on
///
/// Names are display strings chosen by the controller (`cpu`, `rp1`, `board`, …) and vary by
/// host, so they are never matched against a fixed list.
public struct HostTemperature: Codable, Hashable, Identifiable, Sendable {

    /// Names are unique within one report, so they make a stable identity across reports.
    public var id: String { name }
    public let name: String
    public let temperatureF: Double

    enum CodingKeys: String, CodingKey {
        case name
        case temperatureF = "temperature_f"
    }

    public init(name: String, temperatureF: Double) {
        self.name = name
        self.temperatureF = temperatureF
    }
}

/// One fan on the computer a creature's controller runs on (`cpu` for the Pi 5 / CM5 fan
/// connector)
///
/// Both readings are optional and stay `nil` when the host doesn't send them: a fan with no
/// tachometer has no speed, and showing that as 0 rpm would claim the fan has stopped.
public struct HostFan: Codable, Hashable, Identifiable, Sendable {

    /// Names are unique within one report, so they make a stable identity across reports.
    public var id: String { name }
    public let name: String
    /// Speed from the tachometer, if the fan has one.
    public let rpm: Int?
    /// How hard the host is driving the fan, 0–100.
    public let pwmPercent: Double?

    enum CodingKeys: String, CodingKey {
        case name, rpm
        case pwmPercent = "pwm_percent"
    }

    public init(name: String, rpm: Int? = nil, pwmPercent: Double? = nil) {
        self.name = name
        self.rpm = rpm
        self.pwmPercent = pwmPercent
    }

    /// Driven but not turning: the host asks for airflow and the tachometer reads zero.
    /// A fan at 0 % drive reading 0 rpm is simply off, and one with no tachometer can't say.
    public var isStalled: Bool {
        guard let rpm, let pwmPercent else { return false }
        return rpm == 0 && pwmPercent > 0
    }
}

/// A report of the computer a creature's controller is plugged into (a CM5 carrier, a Pi, …)
///
/// The server relays these as `host-sensor-report` messages, about every two seconds per
/// creature. This is deliberately separate from ``BoardSensorReport``: that one is the
/// controller board inside the creature, this one is the host computer driving it.
///
/// What a report holds depends on the host: a Rev B CM5 carrier sends temperatures, power
/// channels and undervoltage; a plain Pi 5 has no power channels; a Pi 4 sends only its CPU
/// temperature and undervoltage.
public struct HostSensorReport: Codable, Hashable, Sendable {

    public let creatureId: CreatureIdentifier
    /// Always present, may be empty.
    public let temperatures: [HostTemperature]
    /// Always present, may be empty. Same shape as ``BoardSensorReport/powerReports``.
    public let powerReports: [BoardPowerSensors]
    /// Present from the controller, usually empty: most hosts have no fan. Read as empty
    /// when absent, since the first 4.9.0 controllers sent reports without it.
    public let fans: [HostFan]
    /// Whether the host says its supply is under voltage. `nil` when the host has no sensor
    /// for it, which is not the same as "fine".
    public let undervoltage: Bool?
    /// When this report was received. The controller doesn't send one, so decoding stamps the
    /// time of arrival unless an encoded copy of a report carries its own.
    public let timestamp: Date

    enum CodingKeys: String, CodingKey {
        case creatureId = "creature_id"
        case temperatures
        case powerReports = "power_reports"
        case fans
        case undervoltage
        case timestamp
    }

    public init(
        creatureId: CreatureIdentifier, temperatures: [HostTemperature],
        powerReports: [BoardPowerSensors], fans: [HostFan] = [], undervoltage: Bool? = nil,
        timestamp: Date = .now
    ) {
        self.creatureId = creatureId
        self.temperatures = temperatures
        self.powerReports = powerReports
        self.fans = fans
        self.undervoltage = undervoltage
        self.timestamp = timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        creatureId = try container.decode(CreatureIdentifier.self, forKey: .creatureId)
        temperatures = try container.decode([HostTemperature].self, forKey: .temperatures)
        powerReports = try container.decode([BoardPowerSensors].self, forKey: .powerReports)
        fans = try container.decodeIfPresent([HostFan].self, forKey: .fans) ?? []
        undervoltage = try container.decodeIfPresent(Bool.self, forKey: .undervoltage)
        timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? .now
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(creatureId, forKey: .creatureId)
        try container.encode(temperatures, forKey: .temperatures)
        try container.encode(powerReports, forKey: .powerReports)
        try container.encode(fans, forKey: .fans)
        try container.encodeIfPresent(undervoltage, forKey: .undervoltage)
        try container.encode(timestamp, forKey: .timestamp)
    }
}

extension HostSensorReport {
    public static func mock() -> HostSensorReport {
        HostSensorReport(
            creatureId: "MockCreatureID",
            temperatures: [
                HostTemperature(name: "cpu", temperatureF: 112.37),
                HostTemperature(name: "rp1", temperatureF: 131.85),
                HostTemperature(name: "board", temperatureF: 91.06),
            ],
            powerReports: [
                BoardPowerSensors(name: "Board In", current: 0.157, power: 3.772, voltage: 24.01),
                BoardPowerSensors(name: "CM5 5V", current: 0.593, power: 3.039, voltage: 5.122),
                BoardPowerSensors(name: "Character", current: 0.0, power: 0.007, voltage: 0.0),
                BoardPowerSensors(name: "PoE", current: 0.128, power: 3.084, voltage: 24.034),
            ],
            fans: [HostFan(name: "cpu", rpm: 2850, pwmPercent: 40.0)],
            undervoltage: false
        )
    }
}
