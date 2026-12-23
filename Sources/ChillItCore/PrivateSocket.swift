import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Programs the IDE starts inherit its open sockets unless told otherwise. A language server started at
/// the wrong moment would then hold a port or keep a closed connection open for as long as it runs.
enum PrivateSocket {
    #if os(Windows)
    typealias Handle = SOCKET
    #else
    typealias Handle = Int32
    #endif

    /// Makes a socket with `create` and keeps it from programs started later. No program starts in between.
    static func make(_ create: () -> Handle) -> Handle {
        FileIOGate.withLock {
            let handle = create()
            #if os(Windows)
            if handle != ~0 { SetHandleInformation(HANDLE(bitPattern: UInt(handle)), DWORD(HANDLE_FLAG_INHERIT), 0) }
            #else
            if handle >= 0 { _ = fcntl(handle, F_SETFD, FD_CLOEXEC) }
            #endif
            return handle
        }
    }
}
