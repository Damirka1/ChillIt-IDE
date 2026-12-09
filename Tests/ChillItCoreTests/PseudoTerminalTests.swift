import ChillItCore
import Foundation
import Synchronization
import Testing

struct PseudoTerminalTests {
    #if os(Windows) || canImport(Darwin)
    @Test
    func runsACommandInAPseudoConsole() throws {
        let terminal = PseudoTerminal()
        let output = Mutex(Data())
        let exited = DispatchSemaphore(value: 0)
        terminal.onOutput = { data in output.withLock { $0.append(data) } }
        terminal.onExit = { _ in exited.signal() }
        #if os(Windows)
        let command = "cmd.exe /c echo chillit-terminal-ok"
        #else
        let command = "echo chillit-terminal-ok"
        #endif
        try terminal.start(commandLine: command,
                           directory: URL(fileURLWithPath: NSTemporaryDirectory()), columns: 80, rows: 10)
        #expect(exited.wait(timeout: .now() + 15) == .success)
        terminal.close()

        let screen = TerminalScreen(columns: 80, rows: 10)
        screen.feed(output.withLock { $0 })
        let text = (screen.scrollback.map(TerminalScreen.text(of:)) + (0..<10).map(screen.text(ofLine:)))
            .joined(separator: "\n")
        #expect(text.contains("chillit-terminal-ok"))
    }
    #endif
}
