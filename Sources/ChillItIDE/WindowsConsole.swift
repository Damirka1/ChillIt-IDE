#if os(Windows)
import WinSDK

enum WindowsConsole {
    /// Release builds link with /SUBSYSTEM:WINDOWS, so ChillIt starts without a console. Console
    /// children (git, language servers, debuggers) would then each open a visible console window.
    /// Attaching to a windowless console once at startup lets every child inherit it instead.
    /// No-op when a console already exists (debug builds, `swift run`), including a windowless
    /// one inherited from the parent: children inherit that one just as well.
    static func attachHiddenIfNeeded() {
        guard GetConsoleWindow() == nil, GetConsoleCP() == 0 else { return }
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
        // once this process is attached. Bounded by time: Sleep rounds up to the 15.6 ms timer
        // tick, so a count of short sleeps once added up to 3 s of startup.
        let deadline = GetTickCount64() + 1000
        while GetTickCount64() < deadline {
            if AttachConsole(info.dwProcessId) { break }
            // Already attached to a console: nothing to wait for.
            if GetLastError() == DWORD(ERROR_ACCESS_DENIED) { break }
            Sleep(1)
        }
        TerminateProcess(info.hProcess, 0)
    }
}
#endif
