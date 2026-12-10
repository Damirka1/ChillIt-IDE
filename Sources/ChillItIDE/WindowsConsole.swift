#if os(Windows)
import WinSDK

enum WindowsConsole {
    /// Release builds link with /SUBSYSTEM:WINDOWS, so ChillIt starts without a console. Console
    /// children (git, language servers, debuggers) would then each open a visible console window.
    /// Attaching to a windowless console once at startup lets every child inherit it instead.
    /// No-op when a console already exists (debug builds, `swift run`).
    static func attachHiddenIfNeeded() {
        guard GetConsoleWindow() == nil else { return }
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        var command = Array("cmd.exe /d /q /k".utf16) + [0]
        guard CreateProcessW(nil, &command, nil, nil, false, DWORD(CREATE_NO_WINDOW), nil, nil, &startup, &info)
        else { return }
        defer {
            CloseHandle(info.hThread)
            CloseHandle(info.hProcess)
        }
        // The helper's console is ready shortly after creation; the console outlives the helper
        // once this process is attached.
        for _ in 0..<200 {
            if AttachConsole(info.dwProcessId) { break }
            Sleep(5)
        }
        TerminateProcess(info.hProcess, 0)
    }
}
#endif
