import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
@_silgen_name("posix_openpt") private func posix_openpt(_ oflag: Int32) -> Int32
@_silgen_name("grantpt") private func grantpt(_ fd: Int32) -> Int32
@_silgen_name("unlockpt") private func unlockpt(_ fd: Int32) -> Int32
@_silgen_name("ptsname") private func ptsname(_ fd: Int32) -> UnsafeMutablePointer<CChar>?
// glibc 2.29+ has it, but Swift's Glibc module on Ubuntu 22.04 does not import the declaration.
@_silgen_name("posix_spawn_file_actions_addchdir_np")
private func spawnActionsAddChdir(_ actions: UnsafeMutablePointer<posix_spawn_file_actions_t>, _ path: UnsafePointer<CChar>) -> Int32
// glibc 2.34+. Linux has no POSIX_SPAWN_CLOEXEC_DEFAULT: the shell closes every inherited descriptor instead.
@_silgen_name("posix_spawn_file_actions_addclosefrom_np")
private func spawnActionsAddClosefrom(_ actions: UnsafeMutablePointer<posix_spawn_file_actions_t>, _ from: Int32) -> Int32
private let POSIX_SPAWN_SETSID: Int32 = 0x80
#endif

/// A shell running in a pseudo console. Output arrives on a background thread
/// through `onOutput`; `onExit` fires once when the shell ends.
public final class PseudoTerminal: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case unsupported
        case system(String, UInt32)

        public var errorDescription: String? {
            switch self {
            case .unsupported: L("The terminal is not available on this platform yet.")
            case .system(let call, let code): "\(call) failed (error \(code))."
            }
        }
    }

    public var onOutput: (@Sendable (Data) -> Void)?
    public var onExit: (@Sendable (UInt32) -> Void)?

    public var processID: UInt32? {
        #if os(Windows)
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let processHandle else { return nil }
        let pid = GetProcessId(processHandle)
        return pid == 0 ? nil : pid
        #elseif canImport(Darwin) || canImport(Glibc)
        lock.lock()
        defer { lock.unlock() }
        return !closed && !exitedReported && childPID > 0 ? UInt32(childPID) : nil
        #else
        return nil
        #endif
    }

    /// The default shell: PowerShell 7, Windows PowerShell, then cmd.
    public static func defaultShell() -> String {
        #if os(Windows)
        if let pwsh = ProcessRunner.locate("pwsh") { return "\"\(pwsh.path)\" -NoLogo" }
        if let powershell = ProcessRunner.locate("powershell") { return "\"\(powershell.path)\" -NoLogo" }
        return "cmd.exe"
        #elseif os(Linux)
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/bash"
        #else
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        #endif
    }

    #if os(Windows)
    private var console: HPCON?
    private var inputWrite: HANDLE?
    private var outputRead: HANDLE?
    private var processHandle: HANDLE?
    private let lock = NSLock()
    private var closed = false

    public init() {}

    deinit { close() }

    /// Starts `commandLine` in `directory` with a `columns`×`rows` console.
    public func start(commandLine: String, directory: URL?, columns: Int, rows: Int) throws {
        var inputRead: HANDLE?, inputWriteEnd: HANDLE?, outputReadEnd: HANDLE?, outputWrite: HANDLE?
        guard CreatePipe(&inputRead, &inputWriteEnd, nil, 0) else { throw Failure.system("CreatePipe", GetLastError()) }
        guard CreatePipe(&outputReadEnd, &outputWrite, nil, 0) else {
            let code = GetLastError()
            CloseHandle(inputRead)
            CloseHandle(inputWriteEnd)
            throw Failure.system("CreatePipe", code)
        }
        var hpc: HPCON?
        let size = COORD(X: SHORT(clamping: columns), Y: SHORT(clamping: rows))
        // CreatePseudoConsole starts conhost.exe, which inherits every inheritable handle at that
        // moment; Foundation briefly marks a launching child's pipes inheritable, so share its gate.
        let result = FileIOGate.withLock { CreatePseudoConsole(size, inputRead, outputWrite, 0, &hpc) }
        // The pseudo console holds its own copies of these ends.
        CloseHandle(inputRead)
        CloseHandle(outputWrite)
        guard result == S_OK, let hpc else {
            CloseHandle(inputWriteEnd)
            CloseHandle(outputReadEnd)
            throw Failure.system("CreatePseudoConsole", UInt32(bitPattern: result))
        }

        var attributeSize: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &attributeSize)
        let attributeBuffer = UnsafeMutableRawPointer.allocate(byteCount: Int(attributeSize), alignment: 16)
        defer { attributeBuffer.deallocate() }
        let attributes: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(attributeBuffer)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &attributeSize) else {
            let code = GetLastError()
            ClosePseudoConsole(hpc)
            CloseHandle(inputWriteEnd)
            CloseHandle(outputReadEnd)
            throw Failure.system("InitializeProcThreadAttributeList", code)
        }
        defer { DeleteProcThreadAttributeList(attributes) }
        // PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: a function-like macro Swift does not import.
        let pseudoConsoleAttribute: DWORD_PTR = 0x0002_0016
        guard UpdateProcThreadAttribute(attributes, 0, pseudoConsoleAttribute, hpc,
                                        SIZE_T(MemoryLayout<HPCON>.size), nil, nil) else {
            let code = GetLastError()
            ClosePseudoConsole(hpc)
            CloseHandle(inputWriteEnd)
            CloseHandle(outputReadEnd)
            throw Failure.system("UpdateProcThreadAttribute", code)
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.lpAttributeList = attributes
        // Null std handles with STARTF_USESTDHANDLES: otherwise a parent whose output is
        // redirected (an IDE launched from a pipe, a test runner) hands those pipes to the shell.
        startup.StartupInfo.dwFlags |= DWORD(STARTF_USESTDHANDLES)
        var info = PROCESS_INFORMATION()
        var command = Array(commandLine.utf16) + [0]
        // A UTF-16 environment block ("k=v\0...\0\0") so the shell sees the SDKs chosen in Settings.
        var environmentBlock: [UInt16] = Toolchain.environment()
            .sorted { $0.key.uppercased() < $1.key.uppercased() }
            .flatMap { Array("\($0.key)=\($0.value)".utf16) + [0] } + [0]
        let directoryPath = directory.map { $0.withUnsafeFileSystemRepresentation { String(cString: $0!) } }
        // Pass the whole STARTUPINFOEXW: a pointer to the StartupInfo field alone may
        // point at a temporary copy, and Windows would not see lpAttributeList after it.
        let created: Bool = FileIOGate.withLock { withUnsafeMutablePointer(to: &startup) { extended in
          extended.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startupPointer in
            let call = { (cwd: UnsafePointer<WCHAR>?) -> Bool in
                // bInheritHandles = false: the shell sees only its console, never our open files.
                environmentBlock.withUnsafeMutableBytes { block in
                    CreateProcessW(nil, &command, nil, nil, false,
                                   DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_UNICODE_ENVIRONMENT),
                                   block.baseAddress, cwd, startupPointer, &info)
                }
            }
            if let directoryPath {
                return directoryPath.withCString(encodedAs: UTF16.self) { call($0) }
            }
            return call(nil)
          }
        } }
        guard created else {
            let code = GetLastError()
            ClosePseudoConsole(hpc)
            CloseHandle(inputWriteEnd)
            CloseHandle(outputReadEnd)
            throw Failure.system("CreateProcessW", code)
        }
        CloseHandle(info.hThread)
        console = hpc
        inputWrite = inputWriteEnd
        outputRead = outputReadEnd
        processHandle = info.hProcess
        startReader()
        startExitWatcher()
    }

    /// The output pipe stays open after the shell exits until the console is
    /// closed, so the reader would block forever: close it when the process ends.
    private func startExitWatcher() {
        guard let processHandle else { return }
        let processBits = Int(bitPattern: processHandle)
        let thread = Thread { [weak self] in
            WaitForSingleObject(HANDLE(bitPattern: processBits), INFINITE)
            self?.closeConsole()
        }
        thread.name = "ChillIt terminal exit watcher"
        thread.start()
    }

    private func closeConsole() {
        lock.lock()
        let console = self.console
        self.console = nil
        lock.unlock()
        if let console { ClosePseudoConsole(console) }
    }

    private func startReader() {
        guard let outputRead else { return }
        let readHandle = Int(bitPattern: outputRead)
        let thread = Thread { [weak self] in
            let handle = HANDLE(bitPattern: readHandle)
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                var count: DWORD = 0
                let ok = buffer.withUnsafeMutableBytes { ReadFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
                guard ok, count > 0 else { break }
                self?.onOutput?(Data(buffer[0..<Int(count)]))
            }
            self?.reportExit()
        }
        thread.name = "ChillIt terminal reader"
        thread.start()
    }

    private func reportExit() {
        var code: DWORD = 0
        lock.lock()
        let process = processHandle
        lock.unlock()
        if let process {
            WaitForSingleObject(process, 2_000)
            GetExitCodeProcess(process, &code)
        }
        onExit?(code)
    }

    /// Sends keyboard input (UTF-8, including escape sequences) to the shell.
    public func write(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let inputWrite else { return }
        data.withUnsafeBytes { bytes in
            var written: DWORD = 0
            _ = WriteFile(inputWrite, bytes.baseAddress, DWORD(bytes.count), &written, nil)
        }
    }

    public func resize(columns: Int, rows: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let console else { return }
        _ = ResizePseudoConsole(console, COORD(X: SHORT(clamping: columns), Y: SHORT(clamping: rows)))
    }

    /// Ends the shell and releases the console.
    public func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let input = inputWrite, process = processHandle
        inputWrite = nil
        lock.unlock()
        if let input { CloseHandle(input) }
        // The exit watcher then closes the console, which ends the reader.
        if let process { TerminateProcess(process, 0) }
    }
    #elseif canImport(Darwin) || canImport(Glibc)
    private var masterFD: Int32 = -1
    private var childPID: pid_t = 0
    private let lock = NSLock()
    private var closed = false
    private var exitedReported = false

    public init() {}

    deinit { close() }

    private static func posixClose(_ fd: Int32) {
        #if canImport(Darwin)
        Darwin.close(fd)
        #else
        Glibc.close(fd)
        #endif
    }

    private static func posixRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.read(fd, buf, count)
        #else
        Glibc.read(fd, buf, count)
        #endif
    }

    private static func posixWrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(fd, buf, count)
        #else
        Glibc.write(fd, buf, count)
        #endif
    }

    private static func setWindowSize(fd: Int32, columns: Int, rows: Int) {
        var ws = winsize(
            ws_row: UInt16(clamping: max(1, rows)),
            ws_col: UInt16(clamping: max(1, columns)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        #if canImport(Darwin)
        _ = ioctl(fd, TIOCSWINSZ, &ws)
        #else
        _ = ioctl(fd, UInt(TIOCSWINSZ), &ws)
        #endif
    }

    /// Starts `commandLine` in `directory` with a `columns`×`rows` POSIX pseudo-terminal.
    public func start(commandLine: String, directory: URL?, columns: Int, rows: Int) throws {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else {
            throw Failure.system("posix_openpt", UInt32(bitPattern: errno))
        }
        guard grantpt(master) == 0 else {
            let code = UInt32(bitPattern: errno)
            Self.posixClose(master)
            throw Failure.system("grantpt", code)
        }
        guard unlockpt(master) == 0 else {
            let code = UInt32(bitPattern: errno)
            Self.posixClose(master)
            throw Failure.system("unlockpt", code)
        }
        guard let namePtr = ptsname(master) else {
            let code = UInt32(bitPattern: errno)
            Self.posixClose(master)
            throw Failure.system("ptsname", code)
        }
        let slavePath = String(cString: namePtr)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)

        Self.setWindowSize(fd: master, columns: columns, rows: rows)

        #if canImport(Darwin)
        var fileActions: posix_spawn_file_actions_t?
        #else
        var fileActions = posix_spawn_file_actions_t()
        #endif
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        // Opening the slave without O_NOCTTY after POSIX_SPAWN_SETSID makes it the controlling tty.
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, slavePath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, STDIN_FILENO, STDERR_FILENO)
        if let directory {
            #if canImport(Darwin)
            posix_spawn_file_actions_addchdir(&fileActions, directory.path)
            #else
            _ = spawnActionsAddChdir(&fileActions, directory.path)
            #endif
        }
        #if !canImport(Darwin)
        // Otherwise the shell keeps the IDE's files and other tools' pipes open, and a reader
        // waiting for the end of such a pipe never gets it while the terminal is open.
        _ = spawnActionsAddClosefrom(&fileActions, STDERR_FILENO + 1)
        #endif

        #if canImport(Darwin)
        var attr: posix_spawnattr_t?
        #else
        var attr = posix_spawnattr_t()
        #endif
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        #if canImport(Darwin)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        #else
        // The shell starts with no signal blocked and SIGPIPE at its default, whatever the
        // spawning thread had: Dispatch threads block signals, and a child inherits that.
        var none = sigset_t(), piped = sigset_t()
        sigemptyset(&none)
        sigemptyset(&piped)
        sigaddset(&piped, SIGPIPE)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &piped)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | 0x04 | 0x08)) // SETSIGDEF | SETSIGMASK
        #endif

        let executable: String
        let argvStrings: [String]
        if FileManager.default.isExecutableFile(atPath: commandLine) {
            executable = commandLine
            argvStrings = [commandLine, "-l"]
        } else {
            executable = "/bin/sh"
            argvStrings = ["/bin/sh", "-c", commandLine]
        }

        var env = Toolchain.environment()
        if env["TERM"] == nil { env["TERM"] = "xterm-256color" }
        if env["COLORTERM"] == nil { env["COLORTERM"] = "truecolor" }
        let envStrings = env.map { "\($0.key)=\($0.value)" }

        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
        var cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]
        defer {
            for ptr in cArgv { free(ptr) }
            for ptr in cEnvp { free(ptr) }
        }

        var pid: pid_t = 0
        // Inside the gate, like other launches: see FileIOGate.
        let spawnResult = FileIOGate.withLock { posix_spawn(&pid, executable, &fileActions, &attr, &cArgv, &cEnvp) }
        guard spawnResult == 0 else {
            Self.posixClose(master)
            throw Failure.system("posix_spawn", UInt32(bitPattern: spawnResult))
        }

        lock.lock()
        masterFD = master
        childPID = pid
        closed = false
        exitedReported = false
        lock.unlock()

        startReader(fd: master)
    }

    private func startReader(fd: Int32) {
        let thread = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { ptr in
                    Self.posixRead(fd, ptr.baseAddress, ptr.count)
                }
                if count > 0 {
                    self?.onOutput?(Data(buffer[0..<count]))
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            self?.reportExit()
        }
        thread.name = "ChillIt terminal reader"
        thread.start()
    }

    private func reportExit() {
        lock.lock()
        guard !exitedReported else { lock.unlock(); return }
        exitedReported = true
        let pid = childPID
        let fd = masterFD
        masterFD = -1
        lock.unlock()

        if fd >= 0 { Self.posixClose(fd) }
        var status: Int32 = 0
        if pid > 0 {
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
        let code: UInt32 = (status & 0x7f) == 0
            ? UInt32((status >> 8) & 0xff)
            : UInt32(128 + (status & 0x7f))
        onExit?(code)
    }

    /// Sends keyboard input (UTF-8, including escape sequences) to the shell.
    public func write(_ data: Data) {
        lock.lock()
        let fd = closed ? -1 : masterFD
        lock.unlock()
        guard fd >= 0, !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Self.posixWrite(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    public func resize(columns: Int, rows: Int) {
        lock.lock()
        let fd = closed ? -1 : masterFD
        lock.unlock()
        guard fd >= 0 else { return }
        Self.setWindowSize(fd: fd, columns: columns, rows: rows)
    }

    /// Ends the shell and releases the pseudo-terminal.
    public func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let fd = masterFD
        let pid = childPID
        masterFD = -1
        lock.unlock()

        if pid > 0 {
            _ = kill(-pid, SIGHUP)
            _ = kill(pid, SIGTERM)
        }
        if fd >= 0 { Self.posixClose(fd) }
    }
    #else
    public init() {}
    public func start(commandLine: String, directory: URL?, columns: Int, rows: Int) throws { throw Failure.unsupported }
    public func write(_ data: Data) {}
    public func resize(columns: Int, rows: Int) {}
    public func close() {}
    #endif
}
