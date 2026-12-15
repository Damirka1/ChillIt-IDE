import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OPError: String, LocalizedError {
    case address = "Enter HTTPS addresses and a Keycloak issuer ending in /realms/<realm>."
    case response = "Unexpected response. Check the server addresses and configuration."
    case login = "Sign in again. Check the realm, audience, api_v3 scope and account link."
    case declined = "Login denied or device code expired."
    case forbidden = "Access denied."
    case missing = "Item not found."
    case conflict = "Changed on server. Reopen the task and review your changes."
    case invalid = "Check required fields, dates and workflow permissions."
    case transition = "The workflow does not allow this status change for you."
    case schedule = "OpenProject schedules these dates automatically (relations or child tasks). Change them in the task or switch it to manual scheduling."
    case uncertain = "Save result unknown. Check OpenProject before trying again."
    case busy = "Too many requests. Try again later."
    case network = "Connection failed. Check the network and TLS certificate."
    case consent = "OpenProject AI access is off or expired."
    public var errorDescription: String? { rawValue }
}

public struct OPProfile: Sendable {
    public let issuer: URL
    public let server: URL
    public let client: String

    public init(issuer: String, server: String, client: String) throws {
        func base(_ raw: String) throws -> URL {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while s.hasSuffix("/") { s.removeLast() }
            guard !s.contains("\\"), !s.contains("%"), !s.contains(".."),
                  let u = URL(string: s), u.scheme == "https", u.host?.isEmpty == false,
                  u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { throw OPError.address }
            return u
        }
        self.issuer = try base(issuer)
        self.server = try base(server)
        guard self.issuer.deletingLastPathComponent().lastPathComponent == "realms",
              client.range(of: #"^[a-zA-Z0-9._-]{1,128}$"#, options: .regularExpression) != nil else { throw OPError.address }
        self.client = client
    }
}

private final class OPRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public actor OpenProjectClient {
    public nonisolated let profile: OPProfile
    private let http: URLSession
    private var access = ""
    private var refresh = ""
    private var expiry = Date.distantPast
    private var renewal: Task<Void, Error>?
    private var closed = false
    public private(set) var currentUserID: Int?
    /// Names of users seen in activities, by ID.
    var userNames: [Int: String] = [:]

    public init(_ profile: OPProfile, configuration: URLSessionConfiguration = .ephemeral) {
        self.profile = profile
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 25
        http = URLSession(configuration: configuration, delegate: OPRedirectPolicy(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }

    public func disconnect() async {
        closed = true
        renewal?.cancel()
        let old = refresh
        refresh = ""
        access = ""
        http.invalidateAndCancel()
        if !old.isEmpty {
            let session = URLSession(configuration: .ephemeral, delegate: OPRedirectPolicy(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            _ = try? await session.data(for: form("revoke", ["token": old, "token_type_hint": "refresh_token"]))
        }
    }

    private func form(_ path: String, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: profile.issuer.appendingPathComponent("protocol/openid-connect/" + path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var values = fields
        values["client_id"] = profile.client
        request.httpBody = Data(values.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: safe) ?? "") }.joined(separator: "&").utf8)
        return request
    }

    private func exchange(_ request: URLRequest, writing: Bool = false) async throws -> (Int, JSONValue) {
        try Task.checkCancellation()
        guard !closed else { throw OPError.login }
        let result: (Data, URLResponse)
        do { result = try await http.data(for: request) }
        catch { throw writing ? OPError.uncertain : OPError.network }
        guard !closed, let response = result.1 as? HTTPURLResponse else { throw OPError.login }
        let code = response.statusCode
        guard (200..<300).contains(code) || (400..<500).contains(code) else {
            throw writing ? OPError.uncertain : OPError.response
        }
        return (code, JSONValue.decode(result.0) ?? .null)
    }

    private func accept(_ token: JSONValue) throws {
        guard let value = token["access_token"]?.stringValue, !value.isEmpty,
              let life = token["expires_in"]?.intValue, life > 0 else { throw OPError.login }
        access = value
        refresh = token["refresh_token"]?.stringValue ?? refresh
        expiry = Date().addingTimeInterval(Double(life - min(30, life / 4)))
    }

    public func login(show: @Sendable (String, URL) -> Void) async throws -> String {
        let (status, device) = try await exchange(form("auth/device", ["scope": "openid api_v3"]))
        let verify = profile.issuer.appendingPathComponent("device")
        guard status == 200, let code = device["device_code"]?.stringValue,
              let user = device["user_code"]?.stringValue, !user.isEmpty,
              device["verification_uri"]?.stringValue == verify.absoluteString,
              let life = device["expires_in"]?.intValue, life > 0 else { throw OPError.response }
        show(user, verify)
        let end = ContinuousClock.now.advanced(by: .seconds(min(900, life)))
        var interval = max(1, device["interval"]?.intValue ?? 5)
        while ContinuousClock.now < end {
            guard interval <= 900 else { throw OPError.declined }
            try await Task.sleep(for: .seconds(interval))
            guard ContinuousClock.now < end else { break }
            let (status, token) = try await exchange(form("token", [
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code", "device_code": code
            ]))
            if status == 200 {
                try accept(token)
                let me = try await api("users/me")
                guard let name = me["name"]?.stringValue else { throw OPError.response }
                currentUserID = me["id"]?.intValue
                return name
            }
            switch token["error"]?.stringValue {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            default: throw OPError.declined
            }
        }
        throw OPError.declined
    }

    private func renew() async throws {
        guard !refresh.isEmpty else { throw OPError.login }
        let (status, token) = try await exchange(form("token", ["grant_type": "refresh_token", "refresh_token": refresh]))
        guard status == 200 else { throw OPError.login }
        try accept(token)
    }

    func api(_ path: String, query: [String: String] = [:], method: String = "GET",
             payload: JSONValue? = nil, writing: Bool = false) async throws -> JSONValue {
        if Date() >= expiry {
            if let renewal { try await renewal.value }
            else {
                let job = Task { try await self.renew() }
                renewal = job
                defer { renewal = nil }
                try await job.value
            }
        }
        let url = profile.server.appendingPathComponent("api/v3/" + path)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw OPError.address }
        if !query.isEmpty {
            parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = parts.url else { throw OPError.address }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        request.httpMethod = method
        if let payload {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = payload.encoded()
        }
        let (status, json) = try await exchange(request, writing: writing)
        switch status {
        case 200..<300 where !json.isNull: return json
        case 401: throw OPError.login
        case 403: throw OPError.forbidden
        case 404: throw OPError.missing
        case 409: throw OPError.conflict
        case 400, 422: throw OPError.invalid
        case 429: throw OPError.busy
        default: throw writing ? OPError.uncertain : OPError.response
        }
    }

    /// Downloads an image for Markdown preview. Attaches the Bearer token only for the configured OpenProject origin.
    public func fetchImageData(for rawPath: String) async throws -> Data {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OPError.address }
        let target: URL
        if trimmed.lowercased().hasPrefix("https://"), let external = URL(string: trimmed) {
            target = external
        } else if trimmed.hasPrefix("/") {
            var comps = URLComponents(url: profile.server, resolvingAgainstBaseURL: false)
            let serverPath = comps?.path ?? ""
            let combined = (!serverPath.isEmpty && !trimmed.hasPrefix(serverPath)) ? (serverPath + trimmed) : trimmed
            comps?.path = combined
            guard let u = comps?.url else { throw OPError.address }
            target = u
        } else if let rel = URL(string: trimmed, relativeTo: profile.server)?.absoluteURL, rel.scheme == "https" {
            target = rel
        } else {
            throw OPError.address
        }
        let sameOrigin = target.scheme == profile.server.scheme && target.host == profile.server.host && target.port == profile.server.port
        var request = URLRequest(url: target)
        request.httpMethod = "GET"
        if sameOrigin {
            if Date() >= expiry {
                if let renewal { try await renewal.value }
                else {
                    let job = Task { try await self.renew() }
                    renewal = job
                    defer { renewal = nil }
                    try await job.value
                }
            }
            if !access.isEmpty {
                request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            }
        }
        let (data, response) = try await http.data(for: request)
        guard let httpResp = response as? HTTPURLResponse, (200..<300).contains(httpResp.statusCode),
              !data.isEmpty, data.count <= 10 * 1024 * 1024 else { throw OPError.response }
        return data
    }
}
