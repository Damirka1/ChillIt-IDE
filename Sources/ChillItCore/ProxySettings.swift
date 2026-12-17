import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if os(Windows)
import ucrt
#elseif canImport(Darwin)
import Darwin
import CFNetwork
#endif

/// Global HTTP / SOCKS5 proxy preferences shared across URLSession clients and child tools.
public struct ProxySettings: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case system
        case manual
        case direct
    }

    public enum Scheme: String, Codable, CaseIterable, Sendable {
        case http
        case socks5
    }

    public var mode: Mode = .system
    public var scheme: Scheme = .http
    public var host: String = ""
    public var port: Int = 8080
    public var username: String = ""
    public var bypass: String = "localhost,127.0.0.1,::1"

    public init(mode: Mode = .system, scheme: Scheme = .http, host: String = "",
                port: Int = 8080, username: String = "", bypass: String = "localhost,127.0.0.1,::1") {
        self.mode = mode
        self.scheme = scheme
        self.host = host
        self.port = port
        self.username = username
        self.bypass = bypass
    }

    public mutating func normalize() {
        host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("http://") { host = String(host.dropFirst(7)); scheme = .http }
        else if host.hasPrefix("https://") { host = String(host.dropFirst(8)); scheme = .http }
        else if host.hasPrefix("socks5://") { host = String(host.dropFirst(9)); scheme = .socks5 }
        else if host.hasPrefix("socks5h://") { host = String(host.dropFirst(10)); scheme = .socks5 }
        while host.hasSuffix("/") { host.removeLast() }
        port = min(65535, max(1, port))
        username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        bypass = bypass.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Formats a proxy URL suitable for `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY`.
    public func proxyURL(password: String = "") -> String? {
        guard mode == .manual else { return nil }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return nil }
        let prefix = scheme == .socks5 ? "socks5h://" : "http://"
        let hostPart = cleanHost.contains(":") && !cleanHost.hasPrefix("[") ? "[\(cleanHost)]" : cleanHost
        let auth: String
        if !username.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let u = username.addingPercentEncoding(withAllowedCharacters: allowed) ?? username
            if !password.isEmpty {
                let p = password.addingPercentEncoding(withAllowedCharacters: allowed) ?? password
                auth = "\(u):\(p)@"
            } else {
                auth = "\(u)@"
            }
        } else {
            auth = ""
        }
        return "\(prefix)\(auth)\(hostPart):\(min(65535, max(1, port)))"
    }

    public var bypassList: [String] {
        bypass.split { $0 == "," || $0 == ";" || $0.isWhitespace }.map(String.init).filter { !$0.isEmpty }
    }
}

/// Applies `ProxySettings` to the process environment (for FoundationNetworking/libcurl and child processes)
/// and to `URLSessionConfiguration` (for Apple CFNetwork).
public enum NetworkProxy {
    public static let secretService = "ChillIt IDE Proxy"
    public static let secretAccount = "proxy"

    private struct State {
        var settings = ProxySettings()
        var password = ""
        var savedEnv: [String: String?]?
    }

    private static let state = Mutex(State())
    private static let envKeys = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
                                  "http_proxy", "https_proxy", "all_proxy", "no_proxy"]

    public static var current: ProxySettings { state.withLock(\.settings) }

    public static func loadSavedPassword() -> String {
        SystemSecretStore(service: secretService).load(secretAccount) ?? ""
    }

    public static func savePassword(_ password: String) {
        let store = SystemSecretStore(service: secretService)
        if password.isEmpty {
            store.delete(secretAccount)
        } else {
            _ = store.save(password, secretAccount)
        }
    }

    public static func apply(_ settings: ProxySettings, password: String? = nil) {
        var clean = settings
        clean.normalize()
        let effectivePassword = state.withLock { s -> String in
            if s.savedEnv == nil {
                var snapshot: [String: String?] = [:]
                let env = ProcessInfo.processInfo.environment
                for key in envKeys { snapshot[key] = env[key] }
                s.savedEnv = snapshot
            }
            s.settings = clean
            if let password { s.password = password }
            return s.password
        }
        switch clean.mode {
        case .system:
            let saved = state.withLock(\.savedEnv) ?? [:]
            for key in envKeys { setEnv(key, saved[key] ?? nil) }
        case .direct:
            for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
                setEnv(key, nil)
            }
            setEnv("NO_PROXY", "*")
            setEnv("no_proxy", "*")
        case .manual:
            if let url = clean.proxyURL(password: effectivePassword) {
                for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
                    setEnv(key, url)
                }
                let noProxy = clean.bypassList.joined(separator: ",")
                setEnv("NO_PROXY", noProxy.isEmpty ? nil : noProxy)
                setEnv("no_proxy", noProxy.isEmpty ? nil : noProxy)
            } else {
                for key in envKeys { setEnv(key, nil) }
            }
        }
    }

    public static func sessionConfiguration(_ base: URLSessionConfiguration = .ephemeral) -> URLSessionConfiguration {
        let config = base
        #if os(macOS)
        let (settings, password) = state.withLock { ($0.settings, $0.password) }
        switch settings.mode {
        case .system:
            break
        case .direct:
            config.connectionProxyDictionary = [:]
        case .manual:
            guard !settings.host.isEmpty else { break }
            var dict: [AnyHashable: Any] = [:]
            let port = min(65535, max(1, settings.port))
            if settings.scheme == .socks5 {
                dict[kCFNetworkProxiesSOCKSEnable as String] = 1
                dict[kCFNetworkProxiesSOCKSProxy as String] = settings.host
                dict[kCFNetworkProxiesSOCKSPort as String] = port
            } else {
                dict[kCFNetworkProxiesHTTPEnable as String] = 1
                dict[kCFNetworkProxiesHTTPProxy as String] = settings.host
                dict[kCFNetworkProxiesHTTPPort as String] = port
                dict[kCFNetworkProxiesHTTPSEnable as String] = 1
                dict[kCFNetworkProxiesHTTPSProxy as String] = settings.host
                dict[kCFNetworkProxiesHTTPSPort as String] = port
            }
            if !settings.username.isEmpty {
                dict[kCFProxyUsernameKey as String] = settings.username
                if !password.isEmpty { dict[kCFProxyPasswordKey as String] = password }
            }
            let bypass = settings.bypassList
            if !bypass.isEmpty {
                dict[kCFNetworkProxiesExceptionsList as String] = bypass
            }
            config.connectionProxyDictionary = dict
        }
        #endif
        return config
    }

    private static func setEnv(_ key: String, _ value: String?) {
        #if os(Windows)
        _ = _putenv_s(key, value ?? "")
        #else
        if let value {
            setenv(key, value, 1)
        } else {
            unsetenv(key)
        }
        #endif
    }
}
