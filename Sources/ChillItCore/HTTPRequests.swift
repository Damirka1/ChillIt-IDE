import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A file of HTTP requests (`.http`, `.rest`) in the format of JetBrains' HTTP Client and VS Code's REST Client.
public struct HTTPRequestFile: Sendable, Equatable {
    public struct Request: Sendable, Equatable {
        /// The line of the method and the address, from zero.
        public var line: Int
        public var name: String
        public var method: String
        public var address: String
        public var headers: [Header] = []
        public var body = ""
        /// `< file`: the body is this file.
        public var bodyFile: String?
    }
    public struct Header: Sendable, Equatable { public var name: String, value: String }

    public var requests: [Request] = []
    /// `@name = value`
    public var variables: [String: String] = [:]

    public static func isRequestFile(_ name: String) -> Bool { ["http", "rest"].contains((name as NSString).pathExtension.lowercased()) }
    public static let environmentFiles = ["http-client.env.json", "http-client.private.env.json"]
    static let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "TRACE"]

    public init(_ lines: [String]) {
        enum Part { case start, headers, body, script }
        var part = Part.start, name = "", body: [String] = []
        func finish() {
            guard part == .headers || part == .body || part == .script, !requests.isEmpty else { return }
            while body.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeLast() }
            requests[requests.count - 1].body = body.joined(separator: "\n")
            body = []
        }
        for (index, line) in lines.enumerated() {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("###") {
                finish()
                name = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                part = .start
                continue
            }
            switch part {
            case .start:
                if text.isEmpty { continue }
                if text.hasPrefix("#") || text.hasPrefix("//") {
                    let comment = text.drop { $0 == "#" || $0 == "/" }.trimmingCharacters(in: .whitespaces)
                    if comment.hasPrefix("@name") { name = comment.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " =")) }
                } else if text.hasPrefix("@"), let equals = text.firstIndex(of: "=") {
                    variables[text[text.index(after: text.startIndex)..<equals].trimmingCharacters(in: .whitespaces)] =
                        text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                } else if let (method, address) = Self.start(text) {
                    requests.append(Request(line: index, name: name, method: method, address: address))
                    part = .headers
                }
            case .headers:
                if text.isEmpty { part = .body }
                else if text.hasPrefix("#") || text.hasPrefix("//") { continue }
                else if line.first?.isWhitespace == true, requests[requests.count - 1].headers.isEmpty {
                    let end = text.range(of: " HTTP/", options: .backwards)?.lowerBound ?? text.endIndex
                    requests[requests.count - 1].address += text[..<end]
                }
                else if let colon = text.firstIndex(of: ":") {
                    requests[requests.count - 1].headers.append(Header(name: String(text[..<colon]), value: text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
                }
            case .body:
                // Scripts of JetBrains' client are not run.
                if body.isEmpty || body.last?.isEmpty == true, text.hasPrefix("> ") || text == ">" { part = text.contains("{%") && !text.contains("%}") ? .script : .body }
                else if body.isEmpty, text.hasPrefix("< "), !text.hasPrefix("< {%") { requests[requests.count - 1].bodyFile = text.dropFirst(2).trimmingCharacters(in: .whitespaces) }
                else { body.append(line) }
            case .script:
                if text.contains("%}") { part = .body }
            }
        }
        finish()
    }

    private static func start(_ text: String) -> (String, String)? {
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        if let last = words.last, last.hasPrefix("HTTP/"), words.count > 1 { words.removeLast() }
        guard let first = words.first else { return nil }
        if methods.contains(first) { return words.count > 1 ? (first, words.dropFirst().joined(separator: " ")) : nil }
        // An address alone is a GET.
        return first.hasPrefix("http://") || first.hasPrefix("https://") || first.hasPrefix("{{") ? ("GET", words.joined(separator: " ")) : nil
    }

    /// The request a line belongs to.
    public func request(at line: Int) -> Request? { requests.last { $0.line <= line } }

    /// The environments of the files next to the requests; the private one adds secrets.
    public static func environments(_ files: [Data]) -> [String: [String: String]] {
        var result: [String: [String: String]] = [:]
        for data in files {
            guard let root = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else { continue }
            for (name, values) in root {
                for (key, value) in values.objectValue ?? [:] {
                    result[name, default: [:]][key] = value.stringValue ?? String(decoding: value.encoded(), as: UTF8.self)
                }
            }
        }
        return result
    }
}

public struct HTTPRequestError: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [HTTPRequestFile.Header]
    public let body: Data
    public let seconds: Double
    public let isCut: Bool

    public var type: String { headers.first { $0.name.lowercased() == "content-type" }?.value.lowercased() ?? "" }
    public var isJSON: Bool { type.contains("json") }

    /// The body to read: JSON with line breaks, a note for pictures and other binary data.
    public var text: String {
        if body.isEmpty { return "" }
        guard let text = String(data: body, encoding: .utf8) ?? (type.hasPrefix("text/") ? String(data: body, encoding: .isoLatin1) : nil), !text.contains("\0") else {
            return L("\(body.count) bytes of \(type.isEmpty ? "data" : type)")
        }
        return isJSON && !isCut ? Self.formatted(text) : text
    }

    /// Breaks JSON into lines without touching numbers or the order of keys.
    static func formatted(_ json: String) -> String {
        var result = "", depth = 0, isString = false, isEscaped = false
        let characters = Array(json.unicodeScalars)
        func newline() { result += "\n" + String(repeating: "  ", count: max(0, depth)) }
        var index = 0
        while index < characters.count {
            let c = characters[index]
            index += 1
            if isString {
                result.unicodeScalars.append(c)
                if isEscaped { isEscaped = false } else if c == "\\" { isEscaped = true } else if c == "\"" { isString = false }
                continue
            }
            switch c {
            case " ", "\n", "\r", "\t": break
            case "\"": isString = true; result += "\""
            case "{", "[":
                var next = index
                while next < characters.count, characters[next].properties.isWhitespace { next += 1 }
                result.unicodeScalars.append(c)
                if next < characters.count, characters[next] == "}" || characters[next] == "]" {
                    result.unicodeScalars.append(characters[next])
                    index = next + 1
                } else { depth += 1; newline() }
            case "}", "]": depth -= 1; newline(); result.unicodeScalars.append(c)
            case ",": result += ","; newline()
            case ":": result += ": "
            default: result.unicodeScalars.append(c)
            }
        }
        return result
    }
}

extension HTTPRequestFile {
    /// Puts the variables in: of the environment first, then of the file. An unknown one is an error, not an empty string.
    func filled(_ text: String, environment: [String: String]) throws -> String {
        var result = "", rest = Substring(text), depth = 0
        while let start = rest.range(of: "{{"), let end = rest.range(of: "}}", range: start.upperBound..<rest.endIndex) {
            result += rest[..<start.lowerBound]
            let name = rest[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespaces)
            switch name {
            case "$uuid", "$guid", "$random.uuid": result += UUID().uuidString.lowercased()
            case "$timestamp": result += String(Int(Date().timeIntervalSince1970))
            case "$isoTimestamp": result += ISO8601DateFormatter().string(from: Date())
            case "$randomInt": result += String(Int.random(in: 0..<1000))
            default:
                guard let value = environment[name] ?? variables[name] else { throw HTTPRequestError(L("The variable \(name) has no value.")) }
                depth += 1
                // A variable may use others; one that uses itself would never end.
                guard depth < 100 else { throw HTTPRequestError(L("The variable \(name) uses itself.")) }
                rest = Substring(value) + rest[end.upperBound...]
                continue
            }
            rest = rest[end.upperBound...]
        }
        return result + rest
    }

    func urlRequest(_ request: Request, environment: [String: String], folder: URL) throws -> URLRequest {
        let address = try filled(request.address, environment: environment).trimmingCharacters(in: .whitespaces)
        let full = address.contains("://") ? address : "http://" + address
        guard let url = URL(string: full) ?? full.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else {
            throw HTTPRequestError(L("This is not an address: \(address)"))
        }
        var result = URLRequest(url: url)
        result.httpMethod = request.method
        result.timeoutInterval = 60
        for header in request.headers {
            result.addValue(try filled(header.value, environment: environment), forHTTPHeaderField: try filled(header.name, environment: environment))
        }
        if let file = request.bodyFile {
            let place = file.hasPrefix("/") ? URL(fileURLWithPath: file) : folder.appendingPathComponent(file)
            result.httpBody = try FileIOGate.read(place)
        } else if !request.body.isEmpty {
            var body = try filled(request.body, environment: environment)
            // A form may be written with a field on each line.
            if result.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("x-www-form-urlencoded") == true {
                body = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined()
            }
            result.httpBody = Data(body.utf8)
        }
        return result
    }

    static let maxBody = 5 * 1024 * 1024

    public func send(_ request: Request, environment: [String: String], folder: URL) async throws -> HTTPResponse {
        do { return try await Self.send(urlRequest(request, environment: environment, folder: folder)) }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
    }

    static func send(_ request: URLRequest) async throws -> HTTPResponse {
        let started = Date()
        let config = NetworkProxy.sessionConfiguration(.ephemeral)
        config.timeoutIntervalForRequest = request.timeoutInterval
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPRequestError(L("The server did not answer with HTTP.")) }
        let headers = http.allHeaderFields.map { Header(name: "\($0.key)", value: "\($0.value)") }.sorted { $0.name.lowercased() < $1.name.lowercased() }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data.prefix(maxBody), seconds: Date().timeIntervalSince(started), isCut: data.count > maxBody)
    }
}
