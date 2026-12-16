import Foundation
import Synchronization

/// Builds an Android app, starts it on a device and follows its log until it ends or is stopped.
///
/// A virtual device that is off boots while Gradle builds and outlives the run. All work happens on its own thread.
public final class AndroidRun: Sendable {
    public enum Event: Sendable {
        case output(String)
        /// The app is open on the device.
        case launched(applicationID: String, device: String)
        /// The app waits for a debugger, reached through this port of the computer.
        case debuggable(applicationID: String, port: Int)
        /// The run is over; nil means it went well.
        case ended(failure: String?)
    }

    private struct State {
        var stopped = false
        var process: Process?
        /// Follows the app's log next to the thread that watches the app.
        var logcat: Process?
        /// The app to close on stop, once it was started.
        var app: (serial: String, id: String)?
        /// The computer's port that leads to the app's debugger.
        var port: (serial: String, number: Int)?
    }

    private struct Stopped: Error {}

    private let config: RunConfiguration
    private let deviceID: String?
    private let hidesEmulator: Bool
    private let isDebugging: Bool
    private let onEvent: @Sendable (Event) -> Void
    private let state = Mutex(State())

    /// `deviceID` is an `AndroidDevice.id`; without it a running device is preferred. An emulator
    /// started here has no window of its own with `hidesEmulator`. With `debugging` the app starts
    /// paused and `debuggable` follows.
    public init(_ config: RunConfiguration, deviceID: String?, hidesEmulator: Bool = false, debugging: Bool = false,
                onEvent: @escaping @Sendable (Event) -> Void) {
        self.config = config
        self.deviceID = deviceID
        self.hidesEmulator = hidesEmulator
        isDebugging = debugging
        self.onEvent = onEvent
    }

    public func start() {
        let thread = Thread { [self] in
            do {
                try run()
                onEvent(.ended(failure: nil))
                removePort()
            } catch is Stopped {
                // `stop()` was asked for; whoever asked already knows.
            } catch {
                onEvent(.ended(failure: error.localizedDescription))
                removePort()
            }
        }
        thread.name = "ChillIt Android run"
        thread.start()
    }

    /// Ends the build or the log and, with `closingApp`, the app on the device. No events follow.
    public func stop(closingApp: Bool = true) {
        let (processes, app) = state.withLock { state -> ([Process], (serial: String, id: String)?) in
            guard !state.stopped else { return ([], nil) }
            state.stopped = true
            defer { state.process = nil; state.logcat = nil }
            return ([state.process, state.logcat].compactMap { $0 }, state.app)
        }
        for process in processes where process.isRunning { process.terminate() }
        DispatchQueue.global(qos: .utility).async { [self] in removePort() }
        guard closingApp, let app, let sdk = AndroidSDK.locate(project: config.directory) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = try? ProcessRunner.run(sdk.adb.path, ["-s", app.serial, "shell", "am", "force-stop", app.id])
        }
    }

    private func removePort() {
        guard let port = state.withLock({ state in defer { state.port = nil }; return state.port }),
              let sdk = AndroidSDK.locate(project: config.directory) else { return }
        _ = try? ProcessRunner.run(sdk.adb.path, ["-s", port.serial, "forward", "--remove", "tcp:\(port.number)"])
    }

    // MARK: - Steps

    private func run() throws {
        guard let sdk = AndroidSDK.locate(project: config.directory) else { throw DebugPreparation.Failure(AndroidSDK.notFound) }
        guard let module = config.file else { throw DebugPreparation.Failure(L("The Android module is missing.")) }
        let environment = sdk.environment()

        guard let device = AndroidDevice.choose(deviceID, from: AndroidDevice.list(sdk: sdk)) else {
            throw DebugPreparation.Failure(L("No Android device. Connect a phone with USB debugging on, or create a virtual device in Android Studio."))
        }
        switch device.state {
        case .unauthorized: throw DebugPreparation.Failure(L("\(device.title) has not allowed USB debugging. Confirm the prompt on its screen."))
        case .offline where device.avd == nil: throw DebugPreparation.Failure(L("\(device.title) is offline. Reconnect it."))
        default: break
        }
        if device.state == .off {
            say(L("Starting \(device.title)…"))
            try AndroidEmulator.start(device, sdk: sdk, hidden: hidesEmulator)
        }

        say(L("Building \(config.command.last ?? "")…"))
        guard try stream(buildCommand(environment), in: config.directory, environment: environment) == 0 else {
            throw DebugPreparation.Failure(L("The build failed."))
        }
        let packages = AndroidPackage.debugPackages(of: module)
        guard let package = packages.first else {
            throw DebugPreparation.Failure("Gradle built no debug APK in \(module.lastPathComponent)/build/outputs/apk.")
        }
        if packages.count > 1 {
            say("Debug variants: \(packages.map(\.variant).joined(separator: ", ")). Using \(package.variant).")
        }

        let serial = try AndroidEmulator.waitUntilBooted(device, sdk: sdk, run: capture, pause: pause) {
            say(L("Waiting for \(device.title) to boot…"))
        }
        func adb(_ arguments: String...) throws -> String { try capture([sdk.adb.path, "-s", serial] + arguments) }

        let abis = try adb("shell", "getprop", "ro.product.cpu.abilist").trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",").map(String.init)
        guard let apk = package.file(for: abis) else {
            throw DebugPreparation.Failure(L("The app was not built for \(device.title) (\(abis.joined(separator: ", ")))."))
        }
        say(L("Installing \(apk.lastPathComponent) on \(device.title)…"))
        let installed = try adb("install", "-r", "-t", WorkspacePaths.display(apk))
        if let problem = Self.installProblem(installed, applicationID: package.applicationID) { throw DebugPreparation.Failure(problem) }

        let resolved = try adb("shell", "cmd", "package", "resolve-activity", "--brief",
                               "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", package.applicationID)
        guard let activity = Self.launchActivity(resolved, applicationID: package.applicationID) else {
            throw DebugPreparation.Failure(L("\(package.applicationID) has no activity to launch."))
        }
        say("Starting \(activity)")
        // -D makes the app wait for a debugger, -S starts it anew.
        let started = try adb("shell", "am", "start", isDebugging ? "-D -S" : "", "-n", "'\(activity)'",
                              "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER")
        if let error = started.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Error") }) {
            throw DebugPreparation.Failure(String(error))
        }
        try state.withLock {
            guard !$0.stopped else { throw Stopped() }
            $0.app = (serial, package.applicationID)
        }
        onEvent(.launched(applicationID: package.applicationID, device: device.title))
        if isDebugging {
            var pid: String?
            for _ in 0..<50 where pid == nil {
                pid = try adb("shell", "pidof", package.applicationID).split(whereSeparator: \.isWhitespace).first.map(String.init)
                if pid.flatMap(Int.init) == nil {
                    pid = nil
                    try pause(0.2)
                }
            }
            guard let pid else { throw DebugPreparation.Failure(L("\(package.applicationID) did not start.")) }
            let answer = try adb("forward", "tcp:0", "jdwp:" + pid).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = Int(answer) else { throw DebugPreparation.Failure("Could not reach the app's debugger port. " + answer) }
            state.withLock { $0.port = (serial, port) }
            onEvent(.debuggable(applicationID: package.applicationID, port: port))
        }
        try follow(package.applicationID, serial: serial, sdk: sdk)
    }

    /// Gradle's own launcher script, or Java with the wrapper on Windows: that Java must be the one
    /// chosen for Android, not the first on PATH.
    private func buildCommand(_ environment: [String: String]) -> [String] {
        var command = config.command
        if command.first == "java", let home = environment["JAVA_HOME"], !home.isEmpty {
            command[0] = WorkspacePaths.display(URL(fileURLWithPath: home).appendingPathComponent("bin/java" + Toolchain.exeSuffix))
        }
        return command + ["--console=plain"]
    }

    /// Shows the app's log until its process is gone.
    private func follow(_ applicationID: String, serial: String, sdk: AndroidSDK) throws {
        var current: String?
        var missing = 0
        while true {
            let result = try captureResult([sdk.adb.path, "-s", serial, "shell", "pidof", applicationID])
            if result.stderrText.contains("not found") || result.stderrText.contains("offline") {
                throw DebugPreparation.Failure(L("The device was disconnected."))
            }
            let pid = result.stdoutText.split(whereSeparator: \.isWhitespace).first.map(String.init)
            if let pid {
                missing = 0
                if pid != current {
                    current = pid
                    try startLog(pid: pid, serial: serial, sdk: sdk)
                }
            } else {
                missing += 1
                // The process takes a moment to appear, and a crash may restart it.
                if current != nil ? missing > 2 : missing > 15 { break }
            }
            try pause(1)
        }
        state.withLock { state in
            state.app = nil
            if let log = state.logcat, log.isRunning { log.terminate() }
            state.logcat = nil
        }
        say(current == nil ? L("\(applicationID) did not start.") : L("\(applicationID) has ended."))
    }

    private func startLog(pid: String, serial: String, sdk: AndroidSDK) throws {
        let process = Process()
        process.executableURL = sdk.adb
        process.arguments = ["-s", serial, "logcat", "-v", "color", "-v", "time", "--pid=" + pid]
        let pipes = try state.withLock { state in
            guard !state.stopped else { throw Stopped() }
            if let old = state.logcat, old.isRunning { old.terminate() }
            let pipes = try FileIOGate.launch(process, input: false, captureError: false)
            state.logcat = process
            return pipes
        }
        let output = pipes.output
        let thread = Thread { [self] in forward(output, of: process) }
        thread.name = "ChillIt Android log"
        thread.start()
    }

    // MARK: - Answers

    static func launchActivity(_ output: String, applicationID: String) -> String? {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix(applicationID + "/") }
    }

    static func installProblem(_ output: String, applicationID: String) -> String? {
        if output.contains("Success") { return nil }
        if output.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
            return L("\(applicationID) on the device is signed with another key. Uninstall it there first; that deletes its data.")
        }
        if output.contains("INSTALL_FAILED_INSUFFICIENT_STORAGE") { return L("The device has no space left for the app.") }
        if output.contains("INSTALL_FAILED_NO_MATCHING_ABIS") { return L("The app was not built for this device's processor.") }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return L("Could not install the app.") + (text.isEmpty ? "" : "\n" + text)
    }

    // MARK: - Processes

    private func say(_ text: String) {
        guard state.withLock({ !$0.stopped }) else { return }
        onEvent(.output("\u{1B}[90m\(text)\u{1B}[0m\n"))
    }

    private func pause(_ seconds: Double) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if state.withLock({ $0.stopped }) { throw Stopped() }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Launches `command` so that `stop()` can end it.
    private func launch(_ command: [String], in directory: URL? = nil, environment: [String: String]? = nil) throws -> (Process, FileIOGate.LaunchedPipes) {
        let tool = command[0]
        guard let executable = tool.contains("/") || tool.contains("\\") ? URL(fileURLWithPath: tool) : ProcessRunner.locate(tool) else {
            throw ProcessRunner.Failure.toolNotFound(tool)
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = Array(command.dropFirst())
        if let directory { process.currentDirectoryURL = directory }
        process.environment = environment
        let pipes = try state.withLock { state in
            guard !state.stopped else { throw Stopped() }
            let pipes = try FileIOGate.launch(process, input: false, captureError: true)
            state.process = process
            return pipes
        }
        return (process, pipes)
    }

    private func finish(_ process: Process) throws -> Int32 {
        process.waitUntilExit()
        try state.withLock {
            guard !$0.stopped else { throw Stopped() }
            $0.process = nil
        }
        return process.terminationStatus
    }

    private func forward(_ pipe: Pipe, of process: Process) {
        let reader = PipeReader(pipe.fileHandleForReading) { process.isRunning }
        var pending = Data()
        func emit(_ data: Data) {
            guard !data.isEmpty, state.withLock({ !$0.stopped }) else { return }
            onEvent(.output(String(decoding: data, as: UTF8.self)))
        }
        while let bytes = reader.next() {
            pending += bytes
            // Whole lines only: the two streams of a build would otherwise mix inside a line.
            guard let end = pending.lastIndex(of: UInt8(ascii: "\n")) else { continue }
            emit(Data(pending[...end]))
            pending = Data(pending[pending.index(after: end)...])
        }
        emit(pending)
    }

    private func stream(_ command: [String], in directory: URL, environment: [String: String]) throws -> Int32 {
        let (process, pipes) = try launch(command, in: directory, environment: environment)
        let done = DispatchSemaphore(value: 0)
        let errorPipe = pipes.error
        let errors = Thread { [self] in
            if let pipe = errorPipe { forward(pipe, of: process) }
            done.signal()
        }
        errors.name = "ChillIt Gradle errors"
        errors.start()
        forward(pipes.output, of: process)
        done.wait()
        return try finish(process)
    }

    private func captureResult(_ command: [String]) throws -> ProcessRunner.Output {
        let (process, pipes) = try launch(command)
        let done = DispatchSemaphore(value: 0)
        let box = ErrorBox()
        let errorPipe = pipes.error
        let reader = Thread {
            if let pipe = errorPipe { box.set(pipe.fileHandleForReading.readDataToEndOfFile()) }
            done.signal()
        }
        reader.start()
        let out = pipes.output.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        return ProcessRunner.Output(status: try finish(process), stdout: out, stderr: box.value)
    }

    /// adb reports failures on either stream, so both are returned.
    private func capture(_ command: [String]) throws -> String {
        let result = try captureResult(command)
        return result.stdoutText + result.stderrText
    }
}

private final class ErrorBox: Sendable {
    private let data = Mutex(Data())
    func set(_ value: Data) { data.withLock { $0 = value } }
    var value: Data { data.withLock { $0 } }
}
