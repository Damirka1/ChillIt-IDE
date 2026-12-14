import Foundation

extension LSPSymbol {
    public var showsUsageCount: Bool { [5, 6, 9, 10, 11, 12, 23, 25].contains(kind) }

    func usageLocations(_ response: JSONValue, in file: URL) -> [LSPLocation]? {
        if response.isNull { return [] }
        guard let items = response.arrayValue else { return nil }
        var seen = Set<LSPLocation>()
        let declaration = WorkspacePaths.display(file)
        return items.compactMap(LSPLocation.parse).filter { location in
            if location.line == line, location.character == character,
               WorkspacePaths.display(location.url) == declaration { return false }
            return seen.insert(location).inserted
        }
    }
}
