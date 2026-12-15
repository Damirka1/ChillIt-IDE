import Foundation

/// Tells when a phone is plugged in or out and when an emulator starts or ends.
public final class AndroidDeviceWatcher: Sendable {
    private let process = Process()

    /// `onChange` comes from a background thread; once at the start, then on every change.
    public init?(sdk: AndroidSDK, onChange: @escaping @Sendable () -> Void) {
        process.executableURL = sdk.adb
        process.arguments = ["track-devices"]
        guard let pipes = try? FileIOGate.launch(process, input: false, captureError: false) else { return nil }
        let output = pipes.output
        let thread = Thread { [process] in
            let reader = PipeReader(output.fileHandleForReading) { process.isRunning }
            while reader.next() != nil { onChange() }
        }
        thread.name = "ChillIt Android devices"
        thread.start()
    }

    public func stop() { if process.isRunning { process.terminate() } }
}
