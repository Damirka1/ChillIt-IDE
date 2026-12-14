import Foundation

public enum DefinitionTarget: Sendable {
    case files([LSPLocation])
    case metadata(MetadataSource)
    case unavailable(String)
}

/// A csharp-ls virtual document. Its URI is an opaque server identifier,
/// never a path for file operations or session restoration.
public struct MetadataSource: Sendable {
    public let uri: String
    public let assembly: String
    public let symbol: String
    public let text: String
    public let range: LSPRange

    struct Target {
        let uri: String
        let range: LSPRange

        init?(_ item: JSONValue) {
            guard let raw = item["uri"]?.stringValue ?? item["targetUri"]?.stringValue,
                  raw.hasPrefix("csharp:/"),
                  let range = LSPRange.parse(item["targetSelectionRange"] ?? item["range"] ?? item["targetRange"]),
                  range.startLine >= 0, range.startCharacter >= 0,
                  (range.endLine, range.endCharacter) >= (range.startLine, range.startCharacter)
            else { return nil }
            // csharp-ls can emit literal spaces in definitions but looks up
            // the escaped identifier when handling csharp/metadata.
            var allowed = CharacterSet.urlPathAllowed
            allowed.insert(charactersIn: "%:")
            guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            self.uri = encoded
            self.range = range
        }
    }

    init?(target: Target, response: JSONValue?) {
        guard let source = response?["source"]?.stringValue, !source.isEmpty,
              let assembly = response?["assemblyName"]?.stringValue,
              let symbol = response?["symbolName"]?.stringValue else { return nil }
        uri = target.uri
        range = target.range
        self.assembly = assembly
        self.symbol = symbol
        text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
