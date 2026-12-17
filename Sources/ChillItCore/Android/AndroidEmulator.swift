import Foundation
import Synchronization

/// Starts virtual devices. A run and the screen panel may ask for the same one at the same time,
/// so the emulators of this process are kept here.
public enum AndroidEmulator {
    private struct Running {
        let process: Process
        let log: URL
        let isHidden: Bool
        let sdk: AndroidSDK
    }

    private static let running = Mutex<[String: Running]>([:])

    /// With `hidden` the emulator has no window: its screen is shown in the IDE.
    static func start(_ device: AndroidDevice, sdk: AndroidSDK, hidden: Bool) throws {
        guard let avd = device.avd else { throw DebugPreparation.Failure(L("\(device.title) is off.")) }
        guard sdk.hasEmulator else { throw DebugPreparation.Failure(L("The Android emulator is not installed. Add it in Android Studio's SDK Manager.")) }
        try running.withLock { running in
            if let current = running[avd], current.process.isRunning { return }
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("chillit-emulator-\(avd).log")
            let process = Process()
            process.executableURL = sdk.emulator
            // Without a window the emulator picks a software renderer unless told otherwise.
            process.arguments = ["-avd", avd] + (hidden ? ["-no-window", "-gpu", "host"] : [])
            process.environment = sdk.environment()
            process.standardInput = FileHandle.nullDevice
            // A file, not a pipe: an emulator with a window keeps writing after the IDE is gone.
            try FileIOGate.withLock {
                try Data().write(to: log)
                let handle = try FileHandle(forWritingTo: log)
                defer { try? handle.close() }
                process.standardOutput = handle
                process.standardError = handle
                try FileIOGate.start(process)
            }
            running[avd] = Running(process: process, log: log, isHidden: hidden, sdk: sdk)
        }
    }

    /// Returns the serial once Android answers. `run` returns a command's output and `pause` waits
    /// for some seconds; both throw when the caller was stopped.
    static func waitUntilBooted(_ device: AndroidDevice, sdk: AndroidSDK, run: ([String]) throws -> String,
                                pause: (Double) throws -> Void, waiting: () -> Void) throws -> String {
        guard let avd = device.avd else {
            guard let serial = device.serial else { throw DebugPreparation.Failure(L("\(device.title) is not connected.")) }
            return serial
        }
        let deadline = Date().addingTimeInterval(240)
        var announced = false
        while Date() < deadline {
            let connected = AndroidDevice.parse(devices: try run([sdk.adb.path, "devices", "-l"])) { serial in
                (try? run([sdk.adb.path, "-s", serial, "emu", "avd", "name"])).flatMap { AndroidDevice.parse(avdName: $0) }
            }
            let current = connected.first { $0.avd == avd }
            if let current, current.state == .ready, let serial = current.serial,
               try run([sdk.adb.path, "-s", serial, "shell", "getprop", "sys.boot_completed"])
                .trimmingCharacters(in: .whitespacesAndNewlines) == "1" { return serial }
            if current == nil, let own = running.withLock({ $0[avd] }), !own.process.isRunning {
                let lines = ((try? FileIOGate.read(own.log)).map { String(decoding: $0, as: UTF8.self) } ?? "")
                    .split(whereSeparator: \.isNewline).suffix(8).joined(separator: "\n")
                throw DebugPreparation.Failure("The emulator did not start.\n" + lines)
            }
            if !announced { waiting(); announced = true }
            try pause(1)
        }
        throw DebugPreparation.Failure(L("\(device.title) did not boot in time."))
    }

    /// Switches a running virtual device off; it saves its state for a quick start next time.
    public static func stop(_ device: AndroidDevice, sdk: AndroidSDK) {
        guard let serial = device.serial, device.avd != nil else { return }
        _ = try? ProcessRunner.run(sdk.adb.path, ["-s", serial, "emu", "kill"])
    }

    /// Turns the virtual device by 90°.
    public static func rotate(_ device: AndroidDevice, sdk: AndroidSDK) {
        guard let serial = device.serial, device.avd != nil else { return }
        _ = try? ProcessRunner.run(sdk.adb.path, ["-s", serial, "emu", "rotate"])
    }

    /// Switches off the emulators without a window that this process started: nobody would see
    /// them run on. Waits only until they were told.
    public static func stopHidden() {
        let hidden = running.withLock { $0.filter { $0.value.isHidden && $0.value.process.isRunning } }
        guard let sdk = hidden.first?.value.sdk else { return }
        let devices = AndroidDevice.connected(sdk: sdk)
        for (avd, emulator) in hidden {
            // Before adb knows the emulator there is no state worth saving.
            if let device = devices.first(where: { $0.avd == avd }) { stop(device, sdk: sdk) } else { emulator.process.terminate() }
        }
    }
}
