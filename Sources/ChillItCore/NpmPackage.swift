import Foundation

/// Reads what the IDE needs from a package.json.
public enum NpmPackage {
    public struct Info: Sendable, Equatable {
        public let name: String?
        /// Script names in file order.
        public let scripts: [String]
        /// Names of dependencies and devDependencies.
        public let dependencies: Set<String>
    }

    public static func info(at packageJSON: URL) -> Info? {
        guard let data = try? FileIOGate.read(packageJSON) else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> Info? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        let scripts = (object["scripts"] as? [String: Any]).map { Array($0.keys) } ?? []
        var dependencies: Set<String> = []
        for key in ["dependencies", "devDependencies", "peerDependencies"] {
            for name in (object[key] as? [String: Any])?.keys ?? [:].keys { dependencies.insert(name) }
        }
        // JSONSerialization loses key order; the order in the file is the one people expect.
        let scriptsBody = text.range(of: "\"scripts\"").map { text[$0.upperBound...] } ?? Substring(text)
        let ordered = scripts.sorted { lhs, rhs in
            let l = scriptsBody.range(of: "\"\(lhs)\"")?.lowerBound ?? scriptsBody.endIndex
            let r = scriptsBody.range(of: "\"\(rhs)\"")?.lowerBound ?? scriptsBody.endIndex
            return l < r
        }
        return Info(name: object["name"] as? String, scripts: ordered, dependencies: dependencies)
    }
}
