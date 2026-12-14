import Foundation
import WorldCore

extension Array where Element == Fact {
    func text(_ predicate: String) -> String? {
        guard case .string(let text)? = first(where: { $0.predicate == predicate })?.value else {
            return nil
        }
        return text
    }

    var orderUpdatedAt: Date? {
        text("order.updated_at").flatMap(WorldJSON.date(from:))
    }

    var orderItems: [String] {
        first { $0.predicate == "order.items" }?.stringValues ?? []
    }
}

extension Fact {
    var stringValues: [String] {
        guard case .array(let values) = value else { return [] }
        return values.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }
}
