import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Web search and page fetching for the agent, with public-address checks and strict size and time limits. Ported
/// from Chiller's BoundedWebService. DNS checks are best effort (the connection resolves the host again), so this is
/// not a network sandbox.
public final class AgentWeb: @unchecked Sendable {
    static let maxQueryChars = 300
    static let maxURLChars = 2_048
    static let maxBodyBytes = 1_000_000
    static let maxOutputChars = 12_000
    static let maxRedirects = 3
    static let timeout: TimeInterval = 12
    /// Below this much readable text a large HTML page is treated as drawn by scripts.
    static let thinTextChars = 2_500

    private let session: URLSession
    private let searchEndpoint: URL

    public init(searchEndpoint: URL = URL(string: "https://html.duckduckgo.com/html/")!) {
        let config = NetworkProxy.sessionConfiguration(.ephemeral)
        config.timeoutIntervalForRequest = Self.timeout
        config.timeoutIntervalForResource = Self.timeout
        config.httpAdditionalHeaders = ["User-Agent": "ChillIt-IDE/1.0 (read-only web tools)",
                                        "Accept": "text/html, text/plain, application/json;q=0.9"]
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        self.searchEndpoint = searchEndpoint
    }

    // MARK: - Tools

    public func search(query: String, limit: Int) async throws -> AgentToolResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxQueryChars else {
            throw AgentToolError("INVALID_ARGUMENTS", "query must contain 1–300 characters")
        }
        guard (1...5).contains(limit) else { throw AgentToolError("INVALID_ARGUMENTS", "limit must be between 1 and 5") }
        var components = URLComponents(url: searchEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        let page = try await get(components.url!)
        guard Self.isHTML(page.contentType) else { throw AgentToolError("UNSUPPORTED_CONTENT", "Search provider returned a non-HTML page") }
        if page.text.prefix(100_000).range(of: "captcha|unusual traffic|automated requests", options: [.regularExpression, .caseInsensitive]) != nil {
            throw AgentToolError("SEARCH_BLOCKED", "Search provider returned a challenge page", recovery: "Try again later or web_fetch a site you know")
        }
        var results: [JSONValue] = []
        for hit in Self.parseResults(page.text) {
            guard let url = Self.resultURL(hit.url, base: searchEndpoint), (try? await checked(url)) != nil else { continue }
            results.append(["title": .string(String(hit.title.prefix(300))), "url": .string(url.absoluteString),
                            "snippet": .string(String(hit.snippet.prefix(700)))])
            if results.count > limit { break }
        }
        // An empty page without the provider's own "no results" notice is a block or a changed layout, not an answer.
        if results.isEmpty, page.text.prefix(200_000).range(of: "no-results|No results found|No more results", options: [.regularExpression, .caseInsensitive]) == nil {
            throw AgentToolError("SEARCH_UNAVAILABLE", "Search returned a page without results or a 'no results' notice; the provider may be limiting requests",
                                 recovery: "Retry once with a different query, or web_fetch a site you know. Do not treat this as 'nothing exists'.")
        }
        let truncated = page.truncated || results.count > limit
        return .success(["query": .string(trimmed), "results": .array(Array(results.prefix(limit))),
                         "source": "DuckDuckGo HTML", "truncated": .bool(truncated)], truncated: truncated)
    }

    public func fetch(url raw: String) async throws -> AgentToolResult {
        guard raw.count <= Self.maxURLChars, let url = URL(string: raw.trimmingCharacters(in: .whitespaces)) else {
            throw AgentToolError("INVALID_URL", "Use an absolute public http or https URL")
        }
        let page = try await get(url)
        let html = Self.isHTML(page.contentType)
        let (title, text) = html ? Self.htmlText(page.text) : ("", page.text)
        let content = String(text.prefix(Self.maxOutputChars))
        let truncated = page.truncated || text.count > Self.maxOutputChars
        var data: [String: JSONValue] = ["url": .string(page.url.absoluteString), "title": .string(String(title.prefix(300))),
                                         "content": .string(content), "content_type": .string(String(page.contentType.prefix(200))),
                                         "truncated": .bool(truncated)]
        // A big page with little readable text is drawn by scripts: its data is not in this text.
        if html, text.trimmingCharacters(in: .whitespacesAndNewlines).count < Self.thinTextChars, page.text.count > text.count * 20 {
            data["note"] = "Little readable text: this page is rendered by scripts, so its data (numbers, tables) is not in this content. Do not infer it; try another source or tell the user it was not found."
        }
        return .success(.object(data), truncated: truncated)
    }

    // MARK: - Transport

    private struct Page {
        let text: String
        let truncated: Bool
        let url: URL
        let contentType: String
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            // Every destination is checked again before it is requested.
            completionHandler(nil)
        }
    }

    private func get(_ start: URL) async throws -> Page {
        var current = try await checked(start)
        var redirects = 0
        while true {
            var request = URLRequest(url: current)
            request.timeoutInterval = Self.timeout
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse else { throw AgentToolError("NETWORK_ERROR", "The response was not HTTP") }
            if (300...399).contains(http.statusCode) {
                redirects += 1
                guard redirects <= Self.maxRedirects else { throw AgentToolError("REDIRECT_LIMIT", "Web page exceeded the redirect limit") }
                guard let location = http.value(forHTTPHeaderField: "Location"), let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                    throw AgentToolError("HTTP_REDIRECT", "Web redirect did not include a destination")
                }
                current = try await checked(next)
                continue
            }
            guard (200...299).contains(http.statusCode) else { throw AgentToolError("HTTP_ERROR", "Web request returned HTTP \(http.statusCode)") }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").trimmingCharacters(in: .whitespaces)
            guard Self.isSupported(contentType) else { throw AgentToolError("UNSUPPORTED_CONTENT", "Only HTML, plain-text, and JSON pages are supported") }
            let over = data.count > Self.maxBodyBytes
            let body = over ? data.prefix(Self.maxBodyBytes) : data
            let text = String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
            return Page(text: text, truncated: over, url: current, contentType: contentType)
        }
    }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        let code = (error as? URLError)?.code
                        continuation.resume(throwing: code == .timedOut
                            ? AgentToolError("TIMEOUT", "Web request exceeded its time limit")
                            : AgentToolError("NETWORK_ERROR", "Web request could not be completed", recovery: "Check connectivity or try another public source"))
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: AgentToolError("NETWORK_ERROR", "Empty network response"))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: { box.cancel() }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDataTask?
        private var cancelled = false
        func set(_ task: URLSessionDataTask) {
            let cancel = lock.locked { self.task = task; return cancelled }
            if cancel { task.cancel() }
        }
        func cancel() { lock.locked { cancelled = true; return task }?.cancel() }
    }

    // MARK: - Address checks

    private func checked(_ url: URL) async throws -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw AgentToolError("INVALID_URL", "Only absolute http/https URLs without credentials are allowed")
        }
        if let port = url.port, port != (scheme == "https" ? 443 : 80) {
            throw AgentToolError("INVALID_URL", "Nonstandard URL ports are not allowed")
        }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !bare.contains("%") else { throw AgentToolError("INVALID_URL", "Scoped IP addresses are not allowed") }
        let addresses = Self.resolve(bare)
        guard !addresses.isEmpty, !addresses.contains(where: Self.isNonPublic) else {
            throw AgentToolError("PRIVATE_ADDRESS_BLOCKED", "URL host must resolve only to public addresses")
        }
        return url
    }

    /// The host's addresses as raw bytes (4 for IPv4, 16 for IPv6).
    static func resolve(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = Int32(SOCK_STREAM)
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var result: [[UInt8]] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let current = node {
            if let address = current.pointee.ai_addr {
                if Int32(current.pointee.ai_family) == AF_INET {
                    address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                        var value = pointer.pointee.sin_addr
                        result.append(withUnsafeBytes(of: &value) { Array($0) })
                    }
                } else if Int32(current.pointee.ai_family) == AF_INET6 {
                    address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
                        var value = pointer.pointee.sin6_addr
                        result.append(withUnsafeBytes(of: &value) { Array($0) })
                    }
                }
            }
            node = current.pointee.ai_next
        }
        return result
    }

    /// Loopback, private, link-local, shared, documentation, multicast and reserved ranges.
    static func isNonPublic(_ bytes: [UInt8]) -> Bool {
        if bytes.count == 4 {
            let a = Int(bytes[0]), b = Int(bytes[1]), c = Int(bytes[2])
            return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b)) ||
                (a == 100 && (64...127).contains(b)) || (a == 192 && (b == 0 || b == 168 || (b == 88 && c == 99))) ||
                (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) || (a == 203 && b == 0 && c == 113) || a >= 224
        }
        if bytes.count == 16 {
            // IPv4-mapped addresses follow the IPv4 rules.
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff { return isNonPublic(Array(bytes[12...])) }
            // Only global unicast (2000::/3) is public; documentation 2001:db8::/32 is not.
            return (bytes[0] & 0xe0) != 0x20 || (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8)
        }
        return true
    }

    // MARK: - HTML

    static func isHTML(_ contentType: String) -> Bool {
        contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() == "text/html" } ?? false
    }

    static func isSupported(_ contentType: String) -> Bool {
        let media = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return media == "text/html" || media == "text/plain" || media == "application/json" ||
            (media.hasPrefix("application/") && media.hasSuffix("+json"))
    }

    struct SearchHit: Equatable {
        let title: String
        let url: String
        let snippet: String
    }

    static func parseResults(_ html: String) -> [SearchHit] {
        let link = try! NSRegularExpression(pattern: #"<a[^>]*class="[^"]*\bresult__a\b[^"]*"[^>]*href="([^"]*)"[^>]*>(.*?)</a>"#,
                                            options: [.caseInsensitive, .dotMatchesLineSeparators])
        let linkReversed = try! NSRegularExpression(pattern: #"<a[^>]*href="([^"]*)"[^>]*class="[^"]*\bresult__a\b[^"]*"[^>]*>(.*?)</a>"#,
                                                    options: [.caseInsensitive, .dotMatchesLineSeparators])
        let snippet = try! NSRegularExpression(pattern: #"class="[^"]*\bresult__snippet\b[^"]*"[^>]*>(.*?)</(?:a|td|div)>"#,
                                               options: [.caseInsensitive, .dotMatchesLineSeparators])
        let range = NSRange(html.startIndex..., in: html)
        var links = link.matches(in: html, range: range)
        if links.isEmpty { links = linkReversed.matches(in: html, range: range) }
        let snippets = snippet.matches(in: html, range: range)
        var hits: [SearchHit] = []
        for (index, match) in links.prefix(20).enumerated() {
            guard let href = Range(match.range(at: 1), in: html), let title = Range(match.range(at: 2), in: html) else { continue }
            // The snippet follows its result's title link; it often carries the answer itself.
            let nextStart = index + 1 < links.count ? links[index + 1].range.location : Int.max
            let text = snippets.first { $0.range.location > match.range.location && $0.range.location < nextStart }
                .flatMap { Range($0.range(at: 1), in: html) }.map { plainText(String(html[$0])) } ?? ""
            let name = plainText(String(html[title]))
            if !name.isEmpty { hits.append(SearchHit(title: name, url: decodeEntities(String(html[href])), snippet: text)) }
        }
        return hits
    }

    static func resultURL(_ raw: String, base: URL) -> URL? {
        let expanded = raw.hasPrefix("//") ? "https:" + raw : raw
        guard let url = URL(string: expanded, relativeTo: base)?.absoluteURL else { return nil }
        if url.host?.lowercased().hasSuffix("duckduckgo.com") == true, url.path.hasPrefix("/l") {
            let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "uddg" }?.value
            return target.flatMap(URL.init(string:))
        }
        return url
    }

    /// Readable text of an HTML page: scripts and styles dropped, blocks on their own lines, tags removed.
    static func htmlText(_ html: String) -> (title: String, text: String) {
        func replace(_ pattern: String, in text: String, with template: String) -> String {
            text.replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive])
        }
        let title = html.range(of: "<title[^>]*>(.*?)</title>", options: [.regularExpression, .caseInsensitive])
            .map { plainText(String(html[$0])) } ?? ""
        var text = replace("<(script|style|noscript|svg|template|title|head)[^>]*>[\\s\\S]*?</\\1>", in: html, with: " ")
        text = replace("<!--[\\s\\S]*?-->", in: text, with: " ")
        text = replace("<(br|/p|/div|/li|/h[1-6]|/tr|/section|/article|/header|/footer|/table)\\b[^>]*>", in: text, with: "\n")
        text = replace("<(td|th)\\b[^>]*>", in: text, with: " | ")
        text = replace("<[^>]+>", in: text, with: " ")
        text = decodeEntities(text)
        let lines = text.split(separator: "\n").map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).joined(separator: " ") }
        return (title, lines.filter { !$0.isEmpty && $0 != "|" }.joined(separator: "\n"))
    }

    static func plainText(_ html: String) -> String {
        decodeEntities(html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        for (entity, value) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
                                ("&apos;", "'"), ("&nbsp;", " "), ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"),
                                ("&laquo;", "«"), ("&raquo;", "»"), ("&copy;", "©")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        let numeric = try! NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);")
        for match in numeric.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let whole = Range(match.range, in: result), let digits = Range(match.range(at: 2), in: result) else { continue }
            let hex = match.range(at: 1).length > 0
            if let code = UInt32(result[digits], radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                result.replaceSubrange(whole, with: String(Character(scalar)))
            }
        }
        return result
    }
}
