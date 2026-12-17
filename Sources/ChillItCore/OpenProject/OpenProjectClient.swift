import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OPError: String, LocalizedError {
    case address = "Check the client ID and HTTPS addresses. Keycloak issuer: …/realms/<realm>."
    case response = "Unexpected response. Check the server addresses and configuration."
    case login = "Sign in again. Keycloak: check realm, audience, api_v3 scope and account link."
    case declined = "Login denied or expired."
    case oauth = "OpenProject rejected the sign-in. Check the client ID and redirect URI."
    case confidential = "Turn off Confidential for this application in OpenProject, then sign in again."
    case port = "Port 47821 is in use by another app. Close it and sign in again."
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
    public var errorDescription: String? { Localization.text(rawValue) }
}

public struct OPProfile: Sendable {
    /// Keycloak realm, or nil to sign in with OpenProject's own OAuth server.
    public let issuer: URL?
    public let server: URL
    public let client: String

    /// What the administrator registers in OpenProject for the browser sign-in.
    public static let redirectURI = OPLoopback.redirectURI

    public init(issuer: String?, server: String, client: String) throws {
        func base(_ raw: String) throws -> URL {
            var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while s.hasSuffix("/") { s.removeLast() }
            guard !s.contains("\\"), !s.contains("%"), !s.contains(".."),
                  let u = URL(string: s), u.scheme == "https", u.host?.isEmpty == false,
                  u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { throw OPError.address }
            return u
        }
        self.issuer = try issuer.map(base)
        self.server = try base(server)
        guard self.issuer.map({ $0.deletingLastPathComponent().lastPathComponent == "realms" }) ?? true,
              client.range(of: #"^[a-zA-Z0-9._-]{1,128}$"#, options: .regularExpression) != nil else { throw OPError.address }
        self.client = client
    }

    /// Names the stored token. Another server, realm or client never gets this one.
    public var account: String { [server.absoluteString, issuer?.absoluteString ?? "", client].joined(separator: "|") }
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

    private let store: SecretStore?

    /// With a `store` the sign-in survives a restart: see `resume()`.
    public init(_ profile: OPProfile, store: SecretStore? = nil, configuration: URLSessionConfiguration = .ephemeral) {
        self.profile = profile
        self.store = store
        let config = NetworkProxy.sessionConfiguration(configuration)
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 25
        http = URLSession(configuration: config, delegate: OPRedirectPolicy(), delegateQueue: nil)
    }

    deinit { http.invalidateAndCancel() }

    public func disconnect() async {
        closed = true
        renewal?.cancel()
        let old = refresh
        refresh = ""
        access = ""
        store?.delete(profile.account)
        http.invalidateAndCancel()
        if !old.isEmpty {
            let session = URLSession(configuration: NetworkProxy.sessionConfiguration(.ephemeral), delegate: OPRedirectPolicy(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            _ = try? await session.data(for: form("revoke", ["token": old, "token_type_hint": "refresh_token"]))
        }
    }

    private func form(_ path: String, _ fields: [String: String]) -> URLRequest {
        let base = profile.issuer?.appendingPathComponent("protocol/openid-connect") ?? profile.server.appendingPathComponent("oauth")
        var request = URLRequest(url: base.appendingPathComponent(path))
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
        if let next = token["refresh_token"]?.stringValue, !next.isEmpty, next != refresh {
            refresh = next
            store?.save(next, profile.account)
        }
        expiry = Date().addingTimeInterval(Double(life - min(30, life / 4)))
    }

    /// Signs in and returns the user's name. `show` gets the page to open and, for Keycloak, the code to enter there.
    public func login(show: @Sendable (String?, URL) -> Void) async throws -> String {
        if let issuer = profile.issuer {
            try await deviceLogin(issuer, show: show)
        } else {
            try await browserLogin(show: show)
        }
        return try await identify()
    }

    /// Continues the stored sign-in and returns the user's name, or nil when nothing is stored.
    /// `OPError.login` means the server no longer accepts it; after other errors it can be tried again.
    public func resume() async throws -> String? {
        guard let token = store?.load(profile.account), !token.isEmpty else { return nil }
        refresh = token
        try await renew()
        return try await identify()
    }

    private func identify() async throws -> String {
        let me = try await api("users/me")
        guard let name = me["name"]?.stringValue else { throw OPError.response }
        currentUserID = me["id"]?.intValue
        return name
    }

    /// Authorization code with PKCE: OpenProject's page sends the browser back to a local port.
    private func browserLogin(show: @Sendable (String?, URL) -> Void) async throws {
        let loopback = try await OPLoopback.open()
        let verifier = Self.randomToken(), state = Self.randomToken()
        guard var parts = URLComponents(url: profile.server.appendingPathComponent("oauth/authorize"), resolvingAgainstBaseURL: false) else {
            throw OPError.address
        }
        parts.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: profile.client),
            URLQueryItem(name: "redirect_uri", value: OPLoopback.redirectURI),
            URLQueryItem(name: "scope", value: "api_v3"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        guard let page = parts.url else { throw OPError.address }
        show(nil, page)
        let code = try await loopback.code(state: state, timeout: 600)
        let (status, token) = try await exchange(form("token", [
            "grant_type": "authorization_code", "code": code,
            "redirect_uri": OPLoopback.redirectURI, "code_verifier": verifier
        ]))
        // The sign-in page already accepted the client ID, so this means the server also wants a secret.
        if token["error"]?.stringValue == "invalid_client" { throw OPError.confidential }
        guard status == 200 else { throw OPError.oauth }
        try accept(token)
    }

    /// 64 characters from the system's secure generator.
    private static func randomToken() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        var generator = SystemRandomNumberGenerator()
        return String((0..<64).map { _ in alphabet.randomElement(using: &generator)! })
    }

    /// PKCE S256: base64url(SHA-256(verifier)) without padding.
    static func challenge(_ verifier: String) -> String {
        let hex = Array(LocalHistoryStore.sha256Hex(Data(verifier.utf8)))
        let digest = stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(String(hex[$0...($0 + 1)]), radix: 16) }
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func deviceLogin(_ issuer: URL, show: @Sendable (String?, URL) -> Void) async throws {
        let (status, device) = try await exchange(form("auth/device", ["scope": "openid api_v3"]))
        let verify = issuer.appendingPathComponent("device")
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
                return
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
        while true {
            let used = refresh
            let (status, token) = try await exchange(form("token", ["grant_type": "refresh_token", "refresh_token": used]))
            if status == 200 { return try accept(token) }
            // Rate limits and the like say nothing about the token.
            guard status == 400 || status == 401 else { throw status == 429 ? OPError.busy : OPError.response }
            // Each token works once. Another window of the IDE may have used it and stored the next one.
            if let stored = store?.load(profile.account), !stored.isEmpty, stored != used {
                refresh = stored
                continue
            }
            refresh = ""
            store?.delete(profile.account)
            throw OPError.login
        }
    }

    /// A signed-in client for tests.
    func useForTests(access token: String) {
        access = token
        expiry = .distantFuture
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
