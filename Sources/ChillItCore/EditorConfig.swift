import Foundation

/// The style of one file from the `.editorconfig` files above it. Nil: they do not say.
public struct EditorConfig: Sendable, Equatable {
    public static let fileName = ".editorconfig"

    public var usesTabs: Bool?
    public var indentWidth: Int?
    public var trimsTrailingWhitespace: Bool?
    public var insertsFinalNewline: Bool?
    /// Columns; 0 when it is switched off.
    public var maxLineLength: Int?
    /// "\n" or "\r\n".
    public var lineEnding: String?

    public init() {}

    /// Reads the files from the folder of `url` up to the one with `root = true`; the nearest one wins.
    public static func of(_ url: URL, read: (URL) -> String? = { url in
        guard FileManager.default.fileExists(atPath: url.path), let data = try? FileIOGate.read(url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }) -> EditorConfig {
        var parts = WorkspacePaths.display(url).replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return EditorConfig() }
        var name = parts.removeLast()
        var found: [(sections: [Section], path: String)] = []
        while !parts.isEmpty {
            let folder = parts.joined(separator: "/")
            if let text = read(URL(fileURLWithPath: folder + "/" + fileName)) {
                let (sections, isRoot) = parse(text)
                found.append((sections, name))
                if isRoot { break }
            }
            name = parts.removeLast() + "/" + name
        }
        var values: [String: String] = [:]
        for (sections, path) in found.reversed() {
            for section in sections where section.matches(path) { values.merge(section.values) { $1 } }
        }
        return EditorConfig(values)
    }

    init(_ values: [String: String]) {
        func value(_ key: String) -> String? { values[key].flatMap { $0 == "unset" ? nil : $0 } }
        func flag(_ key: String) -> Bool? { value(key).flatMap { $0 == "true" ? true : $0 == "false" ? false : nil } }
        func width(_ key: String) -> Int? { value(key).flatMap(Int.init).flatMap { (1...16).contains($0) ? $0 : nil } }
        usesTabs = value("indent_style").flatMap { $0 == "tab" ? true : $0 == "space" ? false : nil }
        indentWidth = width("indent_size") ?? width("tab_width")
        trimsTrailingWhitespace = flag("trim_trailing_whitespace")
        insertsFinalNewline = flag("insert_final_newline")
        maxLineLength = value("max_line_length").flatMap { $0 == "off" ? 0 : Int($0).flatMap { $0 > 0 ? $0 : nil } }
        lineEnding = value("end_of_line").flatMap { $0 == "lf" ? "\n" : $0 == "crlf" ? "\r\n" : nil }
    }

    struct Section {
        let glob: NSRegularExpression?
        var values: [String: String] = [:]

        func matches(_ path: String) -> Bool {
            glob?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
        }
    }

    static func parse(_ text: String) -> (sections: [Section], isRoot: Bool) {
        var sections: [Section] = [], isRoot = false
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                sections.append(Section(glob: regex(String(line.dropFirst().dropLast()))))
            } else if let equals = line.firstIndex(of: "=") {
                let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
                var value = String(line[line.index(after: equals)...])
                for mark in [" #", " ;"] { if let comment = value.range(of: mark) { value = String(value[..<comment.lowerBound]) } }
                value = value.trimmingCharacters(in: .whitespaces).lowercased()
                if sections.isEmpty { if key == "root" { isRoot = value == "true" } } else { sections[sections.count - 1].values[key] = value }
            }
        }
        return (sections, isRoot)
    }

    /// `*` stays in a folder, `**` does not; `{a,b}` and `{1..9}` choose. Without a slash the name counts in any folder.
    static func regex(_ glob: String) -> NSRegularExpression? {
        let source = Array(glob.hasPrefix("/") ? String(glob.dropFirst()) : glob)
        var out = "", depth = 0, i = 0
        while i < source.count {
            let c = source[i]
            switch c {
            case "\\" where i + 1 < source.count:
                i += 1
                out += NSRegularExpression.escapedPattern(for: String(source[i]))
            case "*":
                if i + 1 < source.count, source[i + 1] == "*" {
                    i += 1
                    // "a/**/b" is "a/b" too.
                    if i + 1 < source.count, source[i + 1] == "/", i < 2 || source[i - 2] == "/" { i += 1; out += "(?:.*/)?" } else { out += ".*" }
                } else { out += "[^/]*" }
            case "?": out += "[^/]"
            case "[":
                guard let end = source[i...].firstIndex(of: "]"), end > i + 1 else { out += "\\["; break }
                let isNot = source[i + 1] == "!"
                let set = String(source[(i + (isNot ? 2 : 1))..<end]).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
                out += "[" + (isNot ? "^" : "") + set + "]"
                i = end
            case "{":
                let end = source[i...].firstIndex(of: "}")
                let inner = end.map { String(source[(i + 1)..<$0]) } ?? ""
                let bounds = inner.components(separatedBy: "..").compactMap(Int.init)
                if let end, bounds.count == 2, inner.components(separatedBy: "..").count == 2 {
                    let numbers = (min(bounds[0], bounds[1])...max(bounds[0], bounds[1])).prefix(1_000).map(String.init)
                    out += "(?:" + numbers.joined(separator: "|") + ")"
                    i = end
                } else if end == nil || !inner.contains(",") {
                    out += "\\{"
                } else {
                    depth += 1
                    out += "(?:"
                }
            case "}":
                if depth > 0 { depth -= 1; out += ")" } else { out += "\\}" }
            case "," where depth > 0: out += "|"
            default: out += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        out += String(repeating: ")", count: depth)
        let isPath = glob.contains("/")
        return try? NSRegularExpression(pattern: "^" + (isPath ? "" : "(?:.*/)?") + out + "$")
    }

    /// Whether the file itself is indented with tabs: what is there counts more than the settings.
    public static func isIndentedWithTabs(_ lines: some Sequence<String>) -> Bool {
        var tabs = 0, spaces = 0
        for line in lines.prefix(1_000) {
            if line.hasPrefix("\t") { tabs += 1 } else if line.hasPrefix("  ") { spaces += 1 }
        }
        return tabs > spaces
    }
}

extension EditorSettings {
    /// These settings for one file.
    public func following(_ config: EditorConfig) -> EditorSettings {
        var copy = self
        if let width = config.indentWidth { copy.tabWidth = width }
        if let trims = config.trimsTrailingWhitespace { copy.trimTrailingWhitespace = trims }
        if let ends = config.insertsFinalNewline { copy.ensureFinalNewline = ends }
        if let margin = config.maxLineLength { copy.rightMargin = margin == 0 ? nil : margin }
        return copy
    }
}
