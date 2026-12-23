import Foundation

/// A tree around one symbol, read level by level from the language server.
public enum LSPHierarchy: String, Sendable, CaseIterable {
    case callers, callees, supertypes, subtypes

    public var isCalls: Bool { self == .callers || self == .callees }

    public struct Item: Sendable, Equatable {
        public let name: String
        public let detail: String?
        /// `SymbolKind`.
        public let kind: Int
        /// Where to go: the call for a caller, the declaration otherwise.
        public let place: LSPLocation
        /// How many times it calls or is called.
        public let count: Int
        let raw: JSONValue

        /// The symbol itself, whatever the call.
        public var key: String {
            "\(raw["uri"]?.stringValue ?? "") \(raw["selectionRange"]?["start"]?["line"]?.intValue ?? 0) \(name)"
        }
    }

    fileprivate var prepare: String { isCalls ? "textDocument/prepareCallHierarchy" : "textDocument/prepareTypeHierarchy" }
    fileprivate var method: String {
        switch self {
        case .callers: "callHierarchy/incomingCalls"
        case .callees: "callHierarchy/outgoingCalls"
        case .supertypes: "typeHierarchy/supertypes"
        case .subtypes: "typeHierarchy/subtypes"
        }
    }

    static func item(_ value: JSONValue, callIn caller: JSONValue? = nil, ranges: [JSONValue] = []) -> Item? {
        guard let name = value["name"]?.stringValue, let uri = value["uri"],
              let range = value["selectionRange"] ?? value["range"],
              let place = LSPLocation.parse(["uri": caller?["uri"] ?? uri, "range": ranges.first ?? range]) else { return nil }
        return Item(name: name, detail: value["detail"]?.stringValue, kind: value["kind"]?.intValue ?? 0, place: place,
                    count: max(1, ranges.count), raw: value)
    }

    func items(_ reply: JSONValue?) -> [Item] {
        let values = reply?.arrayValue ?? []
        return values.compactMap { value in
            switch self {
            case .callers: value["from"].flatMap { Self.item($0, callIn: $0, ranges: value["fromRanges"]?.arrayValue ?? []) }
            // The places of the calls are in the function above; its own declaration says more.
            case .callees: value["to"].flatMap { to in
                Self.item(to).map { Item(name: $0.name, detail: $0.detail, kind: $0.kind, place: $0.place,
                                         count: max(1, value["fromRanges"]?.arrayValue?.count ?? 1), raw: to) }
            }
            case .supertypes, .subtypes: Self.item(value)
            }
        }
    }
}

extension LanguageServerClient {
    /// The symbol a tree starts from. Empty when there is nothing at this place.
    public func hierarchyRoots(_ hierarchy: LSPHierarchy, _ url: URL, line: Int, character: Int,
                               completion: @escaping @Sendable ([LSPHierarchy.Item]) -> Void) {
        sendRequest(hierarchy.prepare, position(url, line, character)) { reply in
            completion(reply?.arrayValue?.compactMap { LSPHierarchy.item($0) } ?? [])
        }
    }

    public func hierarchy(_ hierarchy: LSPHierarchy, of item: LSPHierarchy.Item,
                          completion: @escaping @Sendable ([LSPHierarchy.Item]) -> Void) {
        sendRequest(hierarchy.method, ["item": item.raw]) { completion(hierarchy.items($0)) }
    }
}
