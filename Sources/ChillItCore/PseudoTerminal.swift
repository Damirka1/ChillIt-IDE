import Foundation
#if os(Windows)
import WinSDK
#endif

/// A shell running in a pseudo console. Output arrives on a background thread
/// through `onOutput`; `onExit` fires once when the shell ends.
public final class PseudoTerminal: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case unsupported
        case system(String, UInt32)

        public var errorDescription: String? {
            switch self {
            case .unsupported: "The terminal is not available on this platform yet."
            case .system(let call, let code): "\(call) failed (error \(code))."
            }
        }
    }

    public var onOutput: (@Sendable (Data) -> Void)?
    public var onExit: (@Sendable (UInt32) -> Void)?

    /// The default shell: PowerShell 7, Windows PowerShell, then cmd.
    public static func defaultShell() -> String {
        #if os(Windows)
        if let pwsh = ProcessRunner.locate("pwsh") { return "\"\(pwsh.path)\" -NoLogo" }
        if let powershell = ProcessRunner.locate("powershell") { return "\"\(powershell.path)\" -NoLogo" }
        return "cmd.exe"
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
        guard CreatePipe(&inputRead, &inputWriteEnd, nil, 0), CreatePipe(&outputReadEnd, &outputWrite, nil, 0) else {
            throw Failure.system("CreatePipe", GetLastError())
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
            ClosePseudoConsole(hpc)
            throw Failure.system("InitializeProcThreadAttributeList", GetLastError())
        }
        defer { DeleteProcThreadAttributeList(attributes) }
        // PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: a function-like macro Swift does not import.
        let pseudoConsoleAttribute: DWORD_PTR = 0x0002_0016
        guard UpdateProcThreadAttribute(attributes, 0, pseudoConsoleAttribute, hpc,
                                        SIZE_T(MemoryLayout<HPCON>.size), nil, nil) else {
            ClosePseudoConsole(hpc)
            throw Failure.system("UpdateProcThreadAttribute", GetLastError())
        }

        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.lpAttributeList = attributes
        // Null std handles with STARTF_USESTDHANDLES: otherwise a parent whose output is
        // redirected (an IDE launched from a pipe, a test runner) hands those pipes to the shell.
        startup.StartupInfo.dwFlags |= DWORD(STARTF_USESTDHANDLES)
        var info = PROCESS_INFORMATION()
        var command = Array(commandLine.utf16) + [0]
        let directoryPath = directory.map { $0.withUnsafeFileSystemRepresentation { String(cString: $0!) } }
        // Pass the whole STARTUPINFOEXW: a pointer to the StartupInfo field alone may
        // point at a temporary copy, and Windows would not see lpAttributeList after it.
        let created: Bool = FileIOGate.withLock { withUnsafeMutablePointer(to: &startup) { extended in
          extended.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startupPointer in
            let call = { (cwd: UnsafePointer<WCHAR>?) -> Bool in
                // bInheritHandles = false: the shell sees only its console, never our open files.
                CreateProcessW(nil, &command, nil, nil, false,
                               DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_UNICODE_ENVIRONMENT),
                               nil, cwd, startupPointer, &info)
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
    #else
    public init() {}
    public func start(commandLine: String, directory: URL?, columns: Int, rows: Int) throws { throw Failure.unsupported }
    public func write(_ data: Data) {}
    public func resize(columns: Int, rows: Int) {}
    public func close() {}
    #endif
}
