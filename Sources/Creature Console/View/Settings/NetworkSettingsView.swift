import Common
import CreatureAppSupport
import CreatureAppTelemetry
import Foundation
import SwiftUI

struct NetworkSettingsView: View {
    @AppStorage("serverAddress") private var serverAddress: String = ""
    @AppStorage("serverPort") private var serverPort: Int = 0
    @AppStorage("serverUseTLS") private var serverUseTLS: Bool = true
    @AppStorage("serverProxyHost") private var serverProxyHost: String = ""
    @AppStorage("useProxy") private var useProxy: Bool = false
    @AppStorage("activeUniverse") private var activeUniverse: Int = 1
    @AppStorage("sacnMonitorSource") private var sacnMonitorSource: String = "remote"
    @AppStorage("relayHost") private var relayHost: String = "10.69.66.1"
    @AppStorage("sacnRelayPort") private var sacnRelayPort: Int = 1963
    @AppStorage("audioRelayPort") private var audioRelayPort: Int = 1964
    @State private var activeUniverseString: String = ""
    @State private var sacnRelayPortString: String = ""
    @State private var audioRelayPortString: String = ""
    @State private var showUniverseClampHint: Bool = false
    @State private var proxyApiKey: String = ""
    @AppStorage(AppTelemetry.Keys.on) private var telemetryOn = true
    @AppStorage(AppTelemetry.Keys.endpoint) private var telemetryEndpoint =
        AppTelemetry.defaultEndpoint
    @State private var telemetryKey = ""
    @State private var hasLoadedTelemetryKey = false
    @State private var telemetryKeyError: String?
    private let numericFieldWidth: CGFloat = 200
    private let proxyAPIKeyStore = try? ProxyAPIKeyStore(migrateLegacyConsoleKey: true)

    var body: some View {
        ZStack {
            // Background glass layer

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "globe")
                            .font(.system(size: 18, weight: .semibold))
                            .padding(10)
                            .glassEffect(.regular.tint(.accentColor).interactive(), in: .circle)
                        Text("Network Settings")
                            .font(.largeTitle.bold())
                    }
                    .padding(.bottom, 8)

                    // Card 1: Server Connection
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Server Connection", systemImage: "network")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Address")
                                Spacer()
                                TextField("Address", text: $serverAddress)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.URL)
                                        .textContentType(.URL)
                                    #endif
                            }
                            HStack {
                                Text("Port")
                                Spacer()
                                TextField("", value: $serverPort, format: .number)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(width: numericFieldWidth)
                            }
                            Toggle("Use TLS", isOn: $serverUseTLS)
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }

                    // Card 2: Active Universe
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Active Universe", systemImage: "globe")
                            .font(.headline)
                        HStack {
                            Text("Universe ID")
                            Spacer()
                            TextField("1–63999", text: $activeUniverseString)
                                #if os(tvOS)
                                    .textFieldStyle(.plain)
                                #else
                                    .textFieldStyle(.roundedBorder)
                                #endif
                                .frame(width: numericFieldWidth)
                                #if os(iOS) || os(tvOS)
                                    .keyboardType(.numberPad)
                                #endif
                                .onChange(of: activeUniverseString) { oldValue, newValue in
                                    // Keep only digits
                                    let filtered = newValue.filter { $0.isNumber }
                                    if filtered != newValue { activeUniverseString = filtered }
                                    // Clamp to e1.31 valid range (1...63999)
                                    if let value = Int(filtered) {
                                        let clamped = min(max(value, 1), 63999)
                                        if String(clamped) != filtered {
                                            activeUniverseString = String(clamped)
                                            if clamped != value {
                                                showUniverseClampHint = true
                                                Task {
                                                    try? await Task.sleep(for: .seconds(1.2))
                                                    withAnimation(.easeInOut(duration: 0.2)) {
                                                        showUniverseClampHint = false
                                                    }
                                                }
                                            }
                                        }
                                        activeUniverse = clamped
                                    }
                                }
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }

                    // Card 3: Proxy Settings
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Proxy Settings", systemImage: "network.badge.shield.half.filled")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Use Proxy", isOn: $useProxy)

                            HStack {
                                Text("Proxy Host")
                                Spacer()
                                TextField("proxy.example.com", text: $serverProxyHost)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.URL)
                                        .textContentType(.URL)
                                    #endif
                            }

                            HStack {
                                Text("API Key")
                                Spacer()
                                SecureField("API Key", text: $proxyApiKey)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.asciiCapable)
                                    #endif
                                    .onChange(of: proxyApiKey) { oldValue, newValue in
                                        // Save to keychain whenever it changes
                                        try? proxyAPIKeyStore?.setAPIKey(newValue)
                                    }
                            }
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }
                    .onAppear {
                        // Load API key from keychain on appear
                        proxyApiKey = (try? proxyAPIKeyStore?.apiKey()) ?? ""
                    }

                    // Card 4: Network Monitors — the sACN and live-audio monitors both talk
                    // to relays on the same VLAN-connected machine ("creature-cli network
                    // sacn-listen" / "rtp-listen"), so they share one host and differ only
                    // by port. One card, one place to configure both (#72).
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Network Monitors", systemImage: "dot.radiowaves.left.and.right")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Relay Host")
                                Spacer()
                                TextField("10.69.66.1", text: $relayHost)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.URL)
                                        .textContentType(.URL)
                                    #endif
                            }
                            HStack {
                                Text("sACN Source")
                                Spacer()
                                Picker("sACN Source", selection: $sacnMonitorSource) {
                                    Text("Local").tag("local")
                                    Text("Remote").tag("remote")
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 200)
                            }
                            HStack {
                                Text("sACN Relay Port")
                                Spacer()
                                TextField("1963", text: $sacnRelayPortString)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(width: numericFieldWidth)
                                    #if os(iOS) || os(tvOS)
                                        .keyboardType(.numberPad)
                                    #endif
                                    .onChange(of: sacnRelayPortString) { _, newValue in
                                        let filtered = newValue.filter { $0.isNumber }
                                        if filtered != newValue {
                                            sacnRelayPortString = filtered
                                        }
                                        if let value = Int(filtered) {
                                            let clamped = min(max(value, 1), 65_535)
                                            if clamped != value {
                                                sacnRelayPortString = String(clamped)
                                            }
                                            sacnRelayPort = clamped
                                        }
                                    }
                            }
                            HStack {
                                Text("Audio Relay Port")
                                Spacer()
                                TextField("1964", text: $audioRelayPortString)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(width: numericFieldWidth)
                                    #if os(iOS) || os(tvOS)
                                        .keyboardType(.numberPad)
                                    #endif
                                    .onChange(of: audioRelayPortString) { _, newValue in
                                        let filtered = newValue.filter { $0.isNumber }
                                        if filtered != newValue {
                                            audioRelayPortString = filtered
                                        }
                                        if let value = Int(filtered) {
                                            let clamped = min(max(value, 1), 65_535)
                                            if clamped != value {
                                                audioRelayPortString = String(clamped)
                                            }
                                            audioRelayPort = clamped
                                        }
                                    }
                            }
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }

                    // Card 5: Telemetry (#328) - live-control sessions and server calls, as
                    // traces in Honeycomb. The key is the family's, synced like the proxy key.
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Telemetry", systemImage: "chart.bar.xaxis")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Send traces and logs to Honeycomb", isOn: $telemetryOn)

                            HStack {
                                Text("Endpoint")
                                Spacer()
                                TextField(AppTelemetry.defaultEndpoint, text: $telemetryEndpoint)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.URL)
                                        .textContentType(.URL)
                                    #endif
                                    .disabled(!telemetryOn)
                            }

                            HStack {
                                Text("Honeycomb Key")
                                Spacer()
                                SecureField("Ingest Key", text: $telemetryKey)
                                    #if os(tvOS)
                                        .textFieldStyle(.plain)
                                    #else
                                        .textFieldStyle(.roundedBorder)
                                    #endif
                                    .frame(maxWidth: 280)
                                    .autocorrectionDisabled(true)
                                    #if os(iOS) || os(tvOS)
                                        .textInputAutocapitalization(.never)
                                        .keyboardType(.asciiCapable)
                                    #endif
                                    .disabled(!telemetryOn)
                                    .onChange(of: telemetryKey) { _, newValue in
                                        guard hasLoadedTelemetryKey else { return }
                                        saveTelemetryKey(newValue)
                                    }
                            }

                            if let telemetryKeyError {
                                Label(
                                    telemetryKeyError, systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            } else if telemetryOn && hasLoadedTelemetryKey && telemetryKey.isEmpty {
                                Label(
                                    "Honeycomb needs an ingest key for the production environment.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            }

                            Text(
                                "As \(ConsoleTelemetry.serviceName). The Console and Creature TV share this key through iCloud Keychain; the Information Bridge keeps its own. Changes apply at the next launch."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }
                    .onAppear(perform: loadTelemetryKey)

                    Spacer(minLength: 0)
                }
                .padding(24)
            }
        }
        .overlay(alignment: .top) {
            if showUniverseClampHint {
                Text("Clamped to 1–63999")
                    .font(.caption.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular.tint(.yellow), in: .capsule)
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .scale))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showUniverseClampHint)
        .onAppear {
            if activeUniverseString.isEmpty {
                activeUniverseString = String(activeUniverse)
            }
            if sacnRelayPortString.isEmpty {
                sacnRelayPortString = String(sacnRelayPort)
            }
            if audioRelayPortString.isEmpty {
                audioRelayPortString = String(audioRelayPort)
            }
        }
        .onChange(of: activeUniverse) { _, newValue in
            let value = String(newValue)
            if activeUniverseString != value {
                activeUniverseString = value
            }
        }
        .onChange(of: sacnRelayPort) { _, newValue in
            let value = String(newValue)
            if sacnRelayPortString != value {
                sacnRelayPortString = value
            }
        }
    }
}

extension NetworkSettingsView {
    fileprivate func loadTelemetryKey() {
        guard !hasLoadedTelemetryKey else { return }
        defer { hasLoadedTelemetryKey = true }
        do {
            telemetryKey = try ConsoleTelemetry.key.value() ?? ""
            telemetryKeyError = nil
        } catch {
            telemetryKeyError = "Couldn’t read the Honeycomb key: \(error.localizedDescription)"
        }
    }

    fileprivate func saveTelemetryKey(_ value: String) {
        do {
            try ConsoleTelemetry.key.set(value)
            telemetryKeyError = nil
        } catch {
            telemetryKeyError = "Couldn’t save the Honeycomb key: \(error.localizedDescription)"
        }
    }
}

#Preview {
    NetworkSettingsView()
}
