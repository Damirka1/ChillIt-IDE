import Foundation
import Synchronization
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Bytes of a JDWP packet, written in the order the protocol names them.
struct JDWPWriter {
    private(set) var bytes: [UInt8] = []

    mutating func u8(_ value: UInt8) { bytes.append(value) }
    mutating func u32(_ value: Int) { integer(UInt64(truncatingIfNeeded: value), size: 4) }
    mutating func integer(_ value: UInt64, size: Int) {
        for shift in stride(from: (size - 1) * 8, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) }
    }
    mutating func string(_ value: String) { u32(value.utf8.count); bytes += Array(value.utf8) }
}

/// Reads a JDWP packet. Reading past its end gives zeros, so a broken reply cannot crash the IDE.
struct JDWPReader {
    let bytes: [UInt8]
    private(set) var position = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }
    var isAtEnd: Bool { position >= bytes.count }

    mutating func integer(size: Int) -> UInt64 {
        var value: UInt64 = 0
        for _ in 0..<size {
            value = value << 8 | (position < bytes.count ? UInt64(bytes[position]) : 0)
            position += 1
        }
        return value
    }
    mutating func u8() -> UInt8 { UInt8(integer(size: 1)) }
    mutating func i32() -> Int { Int(Int32(truncatingIfNeeded: integer(size: 4))) }
    /// A count can be no larger than the bytes left.
    mutating func count() -> Int { min(max(0, i32()), max(0, bytes.count - position)) }
    mutating func string() -> String {
        let length = count()
        defer { position += length }
        return String(decoding: bytes[min(position, bytes.count)..<min(position + length, bytes.count)], as: UTF8.self)
    }
}

/// A connection to the debugger port of a Java virtual machine, such as the one an Android app
/// runs in (Java Debug Wire Protocol). Commands block until their reply; events come on the reading thread.
final class JDWPConnection: Sendable {
    struct Failure: LocalizedError {
        let code: Int
        var errorDescription: String? {
            switch code {
            case 0: "The connection to the app was lost."
            case 10, 13: "The thread is not paused."
            case 20, 22: "The object is gone."
            case 30: L("The frame is gone.")
            case 35: "The variable is not available here."
            case 101: "The app was built without debug information."
            case 112: L("The app has ended.")
            default: "The app refused the debugger's request (JDWP error \(code))."
            }
        }
    }

    private struct State {
        var next: UInt32 = 1
        var waiting: [UInt32: Waiter] = [:]
        var closed = false
    }

    private final class Waiter: Sendable {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<(code: Int, bytes: [UInt8])>((0, []))
        func finish(_ code: Int, _ bytes: [UInt8]) {
            result.withLock { $0 = (code, bytes) }
            done.signal()
        }
    }

    #if os(Windows)
    private typealias Handle = SOCKET
    #else
    private typealias Handle = Int32
    #endif

    private let handle: Handle
    private let writing = NSLock()
    private let state = Mutex(State())
    private static let handshake = Array("JDWP-Handshake".utf8)

    /// Nil when nothing answers on the loopback port. `onEvent` gets the body of every composite
    /// event, and nil once when the connection is over.
    init?(port: Int, onEvent: @escaping @Sendable (JDWPReader?) -> Void) {
        guard let handle = Self.connect(port: port) else { return nil }
        self.handle = handle
        guard write(Self.handshake), read(Self.handshake.count) == Self.handshake else {
            Self.close(handle)
            return nil
        }
        let thread = Thread { [self] in
            readLoop(onEvent)
            onEvent(nil)
        }
        thread.name = "ChillIt JDWP reader"
        thread.start()
    }

    deinit { Self.close(handle) }

    /// Ends the connection; every waiting command fails.
    func close() {
        let waiting = state.withLock { state -> [Waiter] in
            guard !state.closed else { return [] }
            state.closed = true
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        #if os(Windows)
        _ = shutdown(handle, SD_BOTH)
        #else
        _ = shutdown(handle, Int32(SHUT_RDWR))
        #endif
        for waiter in waiting { waiter.finish(Self.lost, []) }
    }

    /// Stands for a lost connection; the protocol's own code 0 means success.
    private static let lost = -1

    @discardableResult
    func command(_ set: UInt8, _ command: UInt8, timeout: TimeInterval = 15, _ build: (inout JDWPWriter) -> Void = { _ in }) throws -> JDWPReader {
        var body = JDWPWriter()
        build(&body)
        let waiter = Waiter()
        let id = state.withLock { state -> UInt32? in
            guard !state.closed else { return nil }
            defer { state.next &+= 1 }
            state.waiting[state.next] = waiter
            return state.next
        }
        guard let id else { throw Failure(code: 0) }
        var packet = JDWPWriter()
        packet.u32(11 + body.bytes.count)
        packet.integer(UInt64(id), size: 4)
        packet.u8(0)
        packet.u8(set)
        packet.u8(command)
        guard write(packet.bytes + body.bytes) else {
            close()
            throw Failure(code: 0)
        }
        guard waiter.done.wait(timeout: .now() + timeout) == .success else {
            state.withLock { $0.waiting[id] = nil }
            throw DebugPreparation.Failure("The app did not answer the debugger.")
        }
        let result = waiter.result.withLock { $0 }
        guard result.code == 0 else { throw Failure(code: max(0, result.code)) }
        return JDWPReader(result.bytes)
    }

    private func readLoop(_ onEvent: (JDWPReader?) -> Void) {
        while let header = read(11) {
            var reader = JDWPReader(header)
            let length = reader.i32(), id = UInt32(reader.integer(size: 4)), flags = reader.u8()
            let code = Int(reader.integer(size: 2))
            guard (11...(64 << 20)).contains(length), let body = read(length - 11) else { break }
            if flags & 0x80 != 0 {
                state.withLock { $0.waiting.removeValue(forKey: id) }?.finish(code, body)
            } else if code == 64 << 8 | 100 {   // Event.Composite; ART also sends DDM chunks
                onEvent(JDWPReader(body))
            }
        }
        close()
    }

    // MARK: - Socket

    private static func connect(port: Int) -> Handle? {
        guard let port = UInt16(exactly: port) else { return nil }
        #if os(Windows)
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { return nil }
        let handle = PrivateSocket.make { socket(AF_INET, SOCK_STREAM, 0) }
        guard handle != ~0 else { return nil }
        #elseif canImport(Glibc)
        let handle = PrivateSocket.make { socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0) }
        guard handle >= 0 else { return nil }
        #else
        let handle = PrivateSocket.make { socket(AF_INET, SOCK_STREAM, 0) }
        guard handle >= 0 else { return nil }
        #endif
        var address = sockaddr_in()
        #if os(Windows)
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        #else
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        #endif
        address.sin_port = port.bigEndian
        let size = MemoryLayout<sockaddr_in>.size
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                #if os(Windows)
                WinSDK.connect(handle, pointer, Int32(size))
                #elseif canImport(Glibc)
                Glibc.connect(handle, pointer, socklen_t(size))
                #else
                Darwin.connect(handle, pointer, socklen_t(size))
                #endif
            }
        }
        guard result == 0 else {
            close(handle)
            return nil
        }
        var on: Int32 = 1
        #if os(Windows)
        _ = withUnsafeBytes(of: &on) { setsockopt(handle, 6 /* TCP */, 1 /* no delay */, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count)) }
        #else
        setsockopt(handle, Int32(IPPROTO_TCP), TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        #if canImport(Darwin)
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return handle
    }

    private static func close(_ handle: Handle) {
        #if os(Windows)
        closesocket(handle)
        #elseif canImport(Glibc)
        _ = Glibc.close(handle)
        #else
        _ = Darwin.close(handle)
        #endif
    }

    private func write(_ bytes: [UInt8]) -> Bool {
        writing.lock()
        defer { writing.unlock() }
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { buffer -> Int in
                #if os(Windows)
                Int(send(handle, buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), 0))
                #elseif canImport(Glibc)
                send(handle, buffer.baseAddress, buffer.count, Int32(MSG_NOSIGNAL))
                #else
                send(handle, buffer.baseAddress, buffer.count, 0)
                #endif
            }
            guard count > 0 else { return false }
            sent += count
        }
        return true
    }

    private func read(_ count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count), filled = 0
        while filled < count {
            let got = bytes[filled...].withUnsafeMutableBytes { buffer -> Int in
                #if os(Windows)
                Int(recv(handle, buffer.bindMemory(to: CChar.self).baseAddress, Int32(buffer.count), 0))
                #else
                recv(handle, buffer.baseAddress, buffer.count, 0)
                #endif
            }
            guard got > 0 else { return nil }
            filled += got
        }
        return bytes
    }
}
