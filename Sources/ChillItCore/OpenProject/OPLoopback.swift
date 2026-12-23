import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Waits on 127.0.0.1 for the browser to come back from OpenProject's sign-in page (RFC 8252).
///
/// The port is fixed: OpenProject lets its page redirect only to the exact host and port of the
/// registered redirect URI, so a random port would be blocked by the browser.
final class OPLoopback: @unchecked Sendable {
    static let port: UInt16 = 47821
    static let redirectURI = "http://127.0.0.1:\(port)/callback"

    #if os(Windows)
    private typealias Handle = SOCKET
    private static let invalid = ~SOCKET(0)
    #else
    private typealias Handle = Int32
    private static let invalid: Int32 = -1
    #endif

    private let lock = NSLock()
    private var stopped = false
    private let listener: Handle

    /// Opens the port. A sign-in that was just cancelled may hold it for a moment, so busy ports are retried.
    static func open() async throws -> OPLoopback {
        for attempt in 0..<8 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(150)) }
            if let loopback = OPLoopback() { return loopback }
        }
        throw OPError.port
    }

    private init?() {
        #if os(Windows)
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { return nil }
        #endif
        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = Int32(SOCK_STREAM)
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo("127.0.0.1", String(Self.port), &hints, &list) == 0, let info = list else { return nil }
        defer { freeaddrinfo(info) }
        let handle = PrivateSocket.make { socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol) }
        guard handle != Self.invalid else { return nil }
        #if !os(Windows)
        // Windows would let another process share the port with this option.
        var on: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        #if os(Windows)
        let bound = bind(handle, info.pointee.ai_addr, Int32(info.pointee.ai_addrlen))
        #else
        let bound = bind(handle, info.pointee.ai_addr, info.pointee.ai_addrlen)
        #endif
        guard bound == 0, listen(handle, 8) == 0 else {
            Self.close(handle)
            return nil
        }
        listener = handle
    }

    deinit { Self.close(listener) }

    /// The authorization code from the redirect whose `state` matches. Other requests get a 404.
    func code(state: String, timeout: TimeInterval) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    continuation.resume(with: Result { try self.wait(state: state, until: Date().addingTimeInterval(timeout)) })
                }
            }
        } onCancel: {
            lock.withLock { stopped = true }
        }
    }

    private func wait(state: String, until end: Date) throws -> String {
        while Date() < end {
            if lock.withLock({ stopped }) { throw CancellationError() }
            guard Self.readable(listener, milliseconds: 200) else { continue }
            let peer = PrivateSocket.make { accept(listener, nil, nil) }
            guard peer != Self.invalid else { continue }
            defer { Self.close(peer) }
            guard let line = Self.requestLine(peer) else { continue }
            switch Self.parse(line, state: state) {
            case .code(let code):
                Self.respond(peer, "200 OK", L("Access allowed"), L("Close this tab and return to ChillIt IDE, which is finishing the sign-in."))
                return code
            case .denied:
                Self.respond(peer, "200 OK", L("Sign-in was not completed"), L("Return to ChillIt IDE to try again."))
                throw OPError.declined
            case .other:
                Self.respond(peer, "404 Not Found", "Not found", "")
            }
        }
        throw OPError.declined
    }

    enum Reply: Equatable { case code(String), denied, other }

    static func parse(_ requestLine: String, state: String) -> Reply {
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", let url = URLComponents(string: String(parts[1])),
              url.path == "/callback", let items = url.queryItems else { return .other }
        func value(_ name: String) -> String? {
            let found = items.filter { $0.name == name }
            return found.count == 1 ? found[0].value : nil
        }
        guard !state.isEmpty, value("state") == state else { return .other }
        if let code = value("code"), !code.isEmpty { return .code(code) }
        return .denied
    }

    private static func requestLine(_ peer: Handle) -> String? {
        var bytes: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 2048)
        let headerEnd: [UInt8] = [13, 10, 13, 10]
        // Browsers may open a spare connection and send nothing, so silence ends it quickly.
        while bytes.count < 16384, readable(peer, milliseconds: 1000) {
            #if os(Windows)
            let count = buffer.withUnsafeMutableBytes { Int(recv(peer, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count), 0)) }
            #else
            let count = buffer.withUnsafeMutableBytes { recv(peer, $0.baseAddress, $0.count, 0) }
            #endif
            guard count > 0 else { return nil }
            bytes += buffer[0..<count]
            if Data(bytes).range(of: Data(headerEnd)) != nil {
                return String(decoding: bytes.prefix { $0 != 13 }, as: UTF8.self)
            }
        }
        return nil
    }

    private static func respond(_ peer: Handle, _ status: String, _ title: String, _ text: String) {
        let page = "<!doctype html><meta charset=utf-8><title>ChillIt IDE</title>" +
            "<body style=\"font:16px system-ui;margin:20vh auto;max-width:28em;text-align:center\"><h2>\(title)</h2><p>\(text)</p>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\n" +
            "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        let bytes = Array((head + page).utf8)
        #if os(Windows)
        _ = bytes.withUnsafeBytes { send(peer, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count), 0) }
        #elseif canImport(Glibc)
        _ = bytes.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
        #else
        // A browser that already closed the connection must not end the app with SIGPIPE.
        var on: Int32 = 1
        setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = bytes.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
        #endif
    }

    private static func readable(_ handle: Handle, milliseconds: Int32) -> Bool {
        #if os(Windows)
        // POLLRDNORM; the POLLIN macro is not imported.
        var entry = WSAPOLLFD(fd: handle, events: 0x0100, revents: 0)
        return WSAPoll(&entry, 1, milliseconds) > 0
        #else
        var entry = pollfd(fd: handle, events: Int16(POLLIN), revents: 0)
        return poll(&entry, 1, milliseconds) > 0
        #endif
    }

    private static func close(_ handle: Handle) {
        #if os(Windows)
        // WSACleanup is left out: Winsock stays loaded for the rest of the app.
        closesocket(handle)
        #elseif canImport(Glibc)
        _ = Glibc.close(handle)
        #else
        _ = Darwin.close(handle)
        #endif
    }
}
