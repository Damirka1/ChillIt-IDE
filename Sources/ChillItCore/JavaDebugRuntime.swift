import Foundation
import Synchronization

/// Runs the Gradle application with a loopback JDWP listener and obtains a DAP port from JDT LS.
final class JavaDebugRuntime: Sendable {
    private struct State {
        var gradle: Process?
        var server: LanguageServerClient?
        var jdwpPort: Int?
        var adapterPort: Int?
        var gradleExited = false
        var serverExited = false
        var stopped = false
    }

    private let root: URL
    private let scratch: URL
    private let state = Mutex(State())
    private let gradleReady = DispatchSemaphore(value: 0)
    private let serverReady = DispatchSemaphore(value: 0)

    init(root: URL) {
        self.root = root
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-jvm-\(UUID())", isDirectory: true)
    }

    deinit {
        stop()
        try? FileManager.default.removeItem(at: scratch)
    }

    func start(onOutput: @escaping @Sendable (String) -> Void) throws -> (command: [String], jdwpPort: Int) {
        let environment = ProcessInfo.processInfo.environment
        guard let bundle = environment["CHILLIT_JAVA_DEBUG_JAR"], FileManager.default.fileExists(atPath: bundle) else {
            throw DebugPreparation.Failure("Set CHILLIT_JAVA_DEBUG_JAR to the Java Debug Server plugin JAR.")
        }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let jdt = environment["CHILLIT_JDTLS"] ?? "jdtls"
        let server = LanguageServerClient(name: "Java Debug Server",
                                          command: [jdt, "-data", scratch.appendingPathComponent("jdt").path], root: root)
        server.onExit = { [weak self] message in
            guard let self else { return }
            self.state.withLock { $0.serverExited = true }
            self.serverReady.signal()
            onOutput(message + "\n")
        }
        try state.withLock {
            guard !$0.stopped else { throw DebugPreparation.Failure("Debug session stopped.") }
            try server.start(initializationOptions: ["bundles": [.string(bundle)]])
            $0.server = server
        }
        server.executeCommand("vscode.java.startDebugSession") { [weak self] reply in
            guard let self else { return }
            self.state.withLock { $0.adapterPort = reply?.intValue }
            self.serverReady.signal()
        }
        do {
            try startGradle(onOutput: onOutput)
            guard serverReady.wait(timeout: .now() + 120) == .success,
                  let dap = state.withLock({ !$0.stopped && !$0.serverExited ? $0.adapterPort : nil }),
                  (1...65_535).contains(dap) else {
                throw DebugPreparation.Failure("JDT LS did not start the Java Debug Server. Check the plugin and JDK.")
            }
            guard gradleReady.wait(timeout: .now() + 120) == .success,
                  let port = state.withLock({ !$0.stopped && !$0.gradleExited ? $0.jdwpPort : nil }) else {
                throw DebugPreparation.Failure("Gradle did not start a debug JVM. See the debug console.")
            }
            let relay = scratch.appendingPathComponent("ChillItDapRelay.java")
            try FileIOGate.write(Data(Self.relay.utf8), to: relay)
            return ([RunConfigurations.javaCommand(), relay.path, String(dap)], port)
        } catch {
            stop()
            throw error
        }
    }

    private func startGradle(onOutput: @escaping @Sendable (String) -> Void) throws {
        let script = scratch.appendingPathComponent("debug.gradle")
        try FileIOGate.write(Data(Self.initScript.utf8), to: script)
        let command = RunConfigurations.gradleCommand(in: root)
        let tool = command[0]
        let executable = tool.contains("/") || tool.contains("\\") ? URL(fileURLWithPath: tool) : ProcessRunner.locate(tool)
        guard let executable else { throw ProcessRunner.Failure.toolNotFound(tool) }
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = root
        process.arguments = Array(command.dropFirst()) + ["--no-daemon", "--no-configuration-cache", "--console=plain",
                                                        "-I", script.path, "run"]
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.state.withLock { $0.gradleExited = true }
            self.gradleReady.signal()
        }
        let pipes = try state.withLock {
            guard !$0.stopped else { throw DebugPreparation.Failure("Debug session stopped.") }
            let pipes = try FileIOGate.launch(process, input: false, captureError: true)
            $0.gradle = process
            return pipes
        }
        for pipe in [pipes.output, pipes.error].compactMap({ $0 }) {
            let thread = Thread { [weak self] in
                let handle = pipe.fileHandleForReading
                var pending = ""
                while true {
                    let bytes = handle.availableData
                    guard !bytes.isEmpty else { return }
                    let output = String(decoding: bytes, as: UTF8.self)
                    onOutput(output)
                    pending += output
                    while let end = pending.firstIndex(of: "\n") {
                        let line = String(pending[..<end])
                        pending.removeSubrange(...end)
                        guard let port = Self.jdwpPort(in: line), let self else { continue }
                        let first = self.state.withLock { state -> Bool in
                            guard state.jdwpPort == nil else { return false }
                            state.jdwpPort = port
                            return true
                        }
                        if first { self.gradleReady.signal() }
                    }
                    if pending.count > 8192 { pending = String(pending.suffix(1024)) }
                }
            }
            thread.name = "ChillIt Gradle output"
            thread.start()
        }
    }

    static func jdwpPort(in line: String) -> Int? {
        let prefix = "Listening for transport dt_socket at address:"
        guard line.hasPrefix(prefix),
              let port = Int(line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(port) else { return nil }
        return port
    }

    func stop() {
        let instances = state.withLock { state -> (Process?, LanguageServerClient?) in
            guard !state.stopped else { return (nil, nil) }
            state.stopped = true
            let result = (state.gradle, state.server)
            state.gradle = nil
            state.server = nil
            return result
        }
        gradleReady.signal()
        serverReady.signal()
        if let gradle = instances.0, gradle.isRunning { gradle.terminate() }
        instances.1?.stop()
    }

    private static let initScript = """
    gradle.beforeProject { project ->
        project.tasks.withType(org.gradle.api.tasks.JavaExec).configureEach { task ->
            if (task.name == 'run') {
                task.jvmArgs('-agentlib:jdwp=transport=dt_socket,server=y,suspend=y,address=127.0.0.1:0')
            }
        }
    }
    """

    private static let relay = """
    import java.io.IOException;
    import java.net.Socket;

    class ChillItDapRelay {
        public static void main(String[] args) throws IOException {
            try (Socket socket = new Socket("127.0.0.1", Integer.parseInt(args[0]))) {
                Thread input = new Thread(() -> {
                    try {
                        System.in.transferTo(socket.getOutputStream());
                        socket.shutdownOutput();
                    } catch (IOException e) {
                        try { socket.close(); } catch (IOException ignored) { }
                    }
                });
                input.setDaemon(true);
                input.start();
                socket.getInputStream().transferTo(System.out);
            }
        }
    }
    """
}
