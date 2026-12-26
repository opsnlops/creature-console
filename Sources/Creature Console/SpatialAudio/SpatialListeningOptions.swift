#if os(macOS) || os(iOS) || os(tvOS)
    import Accelerate
    import Common
    import Foundation

    /// How the mix reaches this device's ears. A listener's choice, never part of the stage.
    enum SpatialOutputMode: String, CaseIterable, Identifiable, Sendable {
        case spatial
        case mono

        static let defaultsKey = "spatialOutputMode"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .spatial: "Spatial"
            case .mono: "Mono"
            }
        }

        var help: String {
            switch self {
            case .spatial: "Each creature sits where it stands on the stage. Best on headphones."
            case .mono: "Every creature in both ears, near or far. Best on one shared speaker."
            }
        }
    }

    /// How much delay to trade for smooth playback on the network between here and the relay.
    enum SpatialListeningConnection: String, CaseIterable, Identifiable, Sendable {
        case home
        case away
        case rough

        static let defaultsKey = "spatialListeningConnection"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .home: "At Home"
            case .away: "Away from Home"
            case .rough: "Rough Connection"
            }
        }

        var help: String {
            switch self {
            case .home: "In step with the real birds. Needs a fast local network."
            case .away: "Plays 0.4 seconds behind to ride out VPN hiccups."
            case .rough: "Plays 1.5 seconds behind to ride out longer dropouts."
            }
        }

        var cushionMilliseconds: Int {
            switch self {
            case .home: 0
            case .away: 400
            case .rough: 1_500
            }
        }

        var cushionFrames: Int {
            cushionMilliseconds * Int(RTPAudioConstants.sampleRate) / 1_000
        }

        /// How far playback may trail the newest packet before skipping ahead.
        var maximumLagFrames: Int {
            let allowance = self == .home ? 480 : 1_000
            return cushionFrames + allowance * Int(RTPAudioConstants.sampleRate) / 1_000
        }

        /// Always deeper than `maximumLagFrames`: packets must never be evicted before playback
        /// has had the chance to notice that it is too far behind.
        var jitterBufferCapacity: Int {
            maximumLagFrames / Int(RTPAudioConstants.framesPerPacket) + 16
        }
    }

    /// The stage's gains as the audio producer needs them.
    struct SpatialMixGains: Sendable {
        var lanes: [Int: Float] = [:]
        var mutedLanes: Set<Int> = []
        var music: Float = 0.7
        var outputMode = SpatialOutputMode.spatial
    }

    /// Folds every creature and the music into one lane, using the stage's gains and mutes but
    /// none of its geometry.
    enum SpatialMonoDownmix {
        /// Where peaks start being rounded off. Below this the mix is untouched.
        private static let knee: Float = 0.8

        static func mix(
            creatureSamples: [Int: [Float]],
            backgroundSamples: [Float],
            gains: SpatialMixGains
        ) -> [Float] {
            var mix = vDSP.multiply(gains.music, backgroundSamples)
            for (channel, samples) in creatureSamples where !gains.mutedLanes.contains(channel) {
                mix = vDSP.add(
                    multiplication: (samples, gains.lanes[channel] ?? 1), mix)
            }
            guard vDSP.maximumMagnitude(mix) > knee else {
                return mix
            }
            return mix.map(softLimited)
        }

        private static func softLimited(_ sample: Float) -> Float {
            let magnitude = abs(sample)
            guard magnitude > knee else {
                return sample
            }
            let headroom = 1 - knee
            let limited = knee + headroom * tanh((magnitude - knee) / headroom)
            return sample < 0 ? -limited : limited
        }
    }
#endif
