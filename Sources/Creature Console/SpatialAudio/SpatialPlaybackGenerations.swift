#if os(macOS) || os(iOS) || os(tvOS)
    import Common
    import Foundation

    /// Keeps back-to-back playbacks in order while a listening cushion holds unplayed audio.
    ///
    /// The server gives all of its streams new SSRCs for each playback, and a jitter buffer throws
    /// away what it holds when its SSRC changes. That is right with no cushion, but with one it
    /// would cut the end off every line. This holds later playbacks until the current one is done.
    struct SpatialPlaybackGenerations {
        struct HeldPacket {
            let channel: Int
            let packet: OpusRTPPacket
            let arrival: ContinuousClock.Instant
        }

        private struct Generation {
            var sources: [Int: UInt32] = [:]
            var packets: [HeldPacket] = []
        }

        private let maximumHeldPackets: Int
        private var current: [Int: UInt32] = [:]
        private var pending: [Generation] = []
        private var heldPacketCount = 0

        /// The default holds more than 10 seconds of all 17 streams.
        init(maximumHeldPackets: Int = 17 * 1_024) {
            self.maximumHeldPackets = maximumHeldPackets
        }

        var hasPending: Bool { !pending.isEmpty }

        /// Too much is waiting; the listener should give up on the current playback.
        var isOverfull: Bool { heldPacketCount > maximumHeldPackets }

        /// Returns true when the packet belongs to the current playback. Otherwise it is held.
        mutating func admit(_ held: HeldPacket) -> Bool {
            let source = held.packet.synchronizationSource
            if current[held.channel] == source {
                return true
            }
            if current[held.channel] == nil, pending.isEmpty {
                current[held.channel] = source
                return true
            }

            let index =
                pending.firstIndex {
                    $0.sources[held.channel] == nil || $0.sources[held.channel] == source
                } ?? pending.endIndex
            if index == pending.endIndex {
                pending.append(Generation())
            }
            pending[index].sources[held.channel] = source
            pending[index].packets.append(held)
            heldPacketCount += 1
            return false
        }

        /// Makes the next playback current and returns its packets in arrival order.
        mutating func advance() -> [HeldPacket] {
            guard !pending.isEmpty else {
                return []
            }
            let next = pending.removeFirst()
            current = next.sources
            heldPacketCount -= next.packets.count
            return next.packets
        }
    }
#endif
