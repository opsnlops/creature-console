// HostSensorSection.swift
// The computer a creature's controller runs on (issue #312), shown apart from the
// creature's own board.

import Charts
import Common
import Foundation
import SwiftUI

/// Readings from the host computer driving a creature: its temperatures, fans, power channels
/// and undervoltage flag. What's here depends on the host (a CM5 carrier, a Pi 5, a Pi 4), so
/// every part is shown only when the host sends it, and names are shown as they arrive.
struct HostSensorSection: View {
    /// Oldest first.
    let reports: [HostSensorReport]

    private var latest: HostSensorReport? { reports.last }

    var body: some View {
        if let latest {
            VStack(alignment: .leading, spacing: 16) {
                header(latest)

                if latest.undervoltage == true {
                    UndervoltageBanner()
                }

                if latest.temperatures.isEmpty && latest.powerReports.isEmpty
                    && latest.fans.isEmpty
                {
                    Text("This host doesn't report any temperatures, fans or power channels.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !latest.temperatures.isEmpty {
                    HostTemperatureTiles(temperatures: latest.temperatures)
                    if reports.count > 1 {
                        HostTemperatureChart(reports: reports)
                    }
                }

                if !latest.fans.isEmpty {
                    HostFanList(fans: latest.fans)
                }

                if !latest.powerReports.isEmpty {
                    HostPowerTable(channels: latest.powerReports)
                }
            }
            .padding()
            .background(Color.secondary.opacity(0.05))
            .clipShape(.rect(cornerRadius: 12))
        }
    }

    private func header(_ report: HostSensorReport) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("Host Computer", systemImage: "cpu")
                .font(.headline)
            Spacer()
            // nil means the host has no undervoltage sensor, which says nothing either way.
            if report.undervoltage == false {
                Label("Supply OK", systemImage: "bolt.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
    }
}

private struct UndervoltageBanner: View {
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Undervoltage")
                    .fontWeight(.semibold)
                Text("The host computer says its power supply is too low.")
                    .font(.caption)
            }
        } icon: {
            Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                .symbolRenderingMode(.multicolor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.red.opacity(0.15))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.red.opacity(0.5), lineWidth: 1)
        )
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

private struct HostTemperatureTiles: View {
    let temperatures: [HostTemperature]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { tiles }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
                tiles
            }
        }
    }

    private var tiles: some View {
        ForEach(temperatures) { temperature in
            VStack(alignment: .leading, spacing: 4) {
                Text(temperature.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(temperature.temperatureF, format: .number.precision(.fractionLength(1)))
                        .font(.title3.monospacedDigit())
                        .fontWeight(.semibold)
                        .foregroundStyle(
                            HostSensorSection.temperatureColor(temperature.temperatureF))
                    Text("°F")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 90, alignment: .leading)
            .padding(12)
            .background(Color.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityElement(children: .combine)
        }
    }
}

private struct HostTemperatureChart: View {
    let reports: [HostSensorReport]

    private struct Point: Identifiable {
        let timestamp: Date
        let name: String
        let temperatureF: Double
        var id: String { "\(name)@\(timestamp.timeIntervalSinceReferenceDate)" }
    }

    private var points: [Point] {
        reports.flatMap { report in
            report.temperatures.map {
                Point(timestamp: report.timestamp, name: $0.name, temperatureF: $0.temperatureF)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Temperatures (°F)")
                .font(.subheadline)
                .fontWeight(.medium)

            Chart(points) { point in
                LineMark(
                    x: .value("Time", point.timestamp),
                    y: .value("Temperature (°F)", point.temperatureF)
                )
                .foregroundStyle(by: .value("Sensor", point.name))
                .interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3))
            }
            .frame(height: 120)
            .padding(12)
            .background(Color.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: 8))
        }
    }
}

private struct HostFanList: View {
    let fans: [HostFan]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(fans.count == 1 ? "Fan" : "Fans")
                .font(.subheadline)
                .fontWeight(.medium)

            VStack(spacing: 12) {
                ForEach(fans) { fan in
                    HostFanRow(fan: fan)
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: 8))
        }
    }
}

private struct HostFanRow: View {
    let fan: HostFan

    /// Spin the symbol only when the tachometer says the fan is actually turning.
    private var isTurning: Bool { (fan.rpm ?? 0) > 0 }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "fan.fill")
                .font(.title3)
                .foregroundStyle(fan.isStalled ? .orange : isTurning ? .accentColor : .secondary)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: isTurning)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(fan.name)
                Text(speedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(fan.isStalled ? .orange : .secondary)
            }
            .frame(minWidth: 110, alignment: .leading)

            // Drive level: how hard the host is asking the fan to work. A linear ProgressView
            // rather than a Gauge, because Gauge doesn't exist on tvOS.
            if let pwmPercent = fan.pwmPercent {
                ProgressView(value: min(max(pwmPercent, 0), 100), total: 100) {
                    Text("Drive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } currentValueLabel: {
                    Text("\(pwmPercent.formatted(.number.precision(.fractionLength(0)))) %")
                        .monospacedDigit()
                }
                .progressViewStyle(.linear)
                .tint(fan.isStalled ? .orange : .accentColor)
            } else {
                Text("No drive level reported")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var speedText: String {
        if fan.isStalled { return "Not turning" }
        guard let rpm = fan.rpm else { return "No tachometer" }
        return rpm == 0 ? "Off" : "\(rpm.formatted()) rpm"
    }
}

private struct HostPowerTable: View {
    let channels: [BoardPowerSensors]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Power Channels")
                .font(.subheadline)
                .fontWeight(.medium)

            // No healthy/unhealthy colouring: channel names vary by carrier, and some read
            // about zero by design (on Rev B the Character channel's sense resistor is
            // bypassed), so a low number here isn't a fault.
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Channel").gridColumnAlignment(.leading)
                    Text("Voltage")
                    Text("Current")
                    Text("Power")
                }
                .fontWeight(.medium)

                Divider()

                ForEach(channels) { channel in
                    GridRow {
                        Text(channel.name)
                        reading(channel.voltage, unit: "V", fractionLength: 2)
                        reading(channel.current, unit: "A", fractionLength: 3)
                        reading(channel.power, unit: "W", fractionLength: 2)
                    }
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.1))
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private func reading(_ value: Double, unit: String, fractionLength: Int) -> some View {
        Text("\(value.formatted(.number.precision(.fractionLength(fractionLength)))) \(unit)")
            .monospacedDigit()
    }
}

extension HostSensorSection {
    /// Bands for a Raspberry Pi-class host. The Pi 5 starts throttling at 80 °C (176 °F) and
    /// spends a normal working day around 40–60 °C, so numbers that would be warm for a
    /// creature's board are ordinary here.
    static func temperatureColor(_ temperatureF: Double) -> Color {
        switch temperatureF {
        case ..<150: return .green  // under ~65 °C
        case 150..<176: return .orange  // getting warm, not yet throttling
        default: return .red  // at or past the throttle point
        }
    }
}

#Preview {
    ScrollView {
        HostSensorSection(reports: [HostSensorReport.mock()])
            .padding()
    }
}
