import Foundation

/// Body of `POST /animation/ad-hoc-stream/exchange/{sessionId}/play` — replay a
/// whole streamed exchange on the creatures (creature-console#322,
/// creature-server#289).
///
/// Deliberately empty: it encodes as `{}`, and the server rejects any field with a
/// 400. A replay only takes over idle creatures — a running playlist makes it answer
/// 409 instead of being interrupted — so there's no `resume_playlist` to send.
public struct PlayExchangeRequestDTO: Codable, Equatable, Sendable {
    public init() {}
}
