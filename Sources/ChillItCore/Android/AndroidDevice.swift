import Foundation

/// Something an Android app can run on: a connected device, a running emulator or a virtual
/// device that is switched off.
public struct AndroidDevice: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable { case ready, offline, unauthorized, off }

    /// Stable across restarts, so a project remembers it: an emulator's serial changes, its name does not.
    public let id: String
    public let title: String
    /// What adb calls it; nil while a virtual device is off.
    public let serial: String?
    /// The virtual device's name, for emulators.
    public let avd: String?
    public let state: State

    public var isUsable: Bool { state == .ready || state == .off }

    init(serial: String, model: String?, state: State) {
        id = "device:" + serial
        title = model ?? serial
        self.serial = serial
        avd = nil
        self.state = state
    }

    init(avd: String, serial: String?, state: State) {
        id = "avd:" + avd
        title = avd.replacingOccurrences(of: "_", with: " ")
        self.serial = serial
        self.avd = avd
        self.state = state
    }

    /// Connected devices first, then virtual ones. Runs adb and the emulator; call it off the main thread.
    public static func list(sdk: AndroidSDK) -> [AndroidDevice] {
        let devices = connected(sdk: sdk)
        guard sdk.hasEmulator else { return devices }
        let avds = parse(avds: (try? ProcessRunner.run(sdk.emulator.path, ["-list-avds"]))?.stdoutText ?? "")
        return merge(devices, avds: avds)
    }

    static func connected(sdk: AndroidSDK) -> [AndroidDevice] {
        let output = (try? ProcessRunner.run(sdk.adb.path, ["devices", "-l"]))?.stdoutText ?? ""
        return parse(devices: output) { serial in
            (try? ProcessRunner.run(sdk.adb.path, ["-s", serial, "emu", "avd", "name"])).flatMap { parse(avdName: $0.stdoutText) }
        }
    }

    static func merge(_ devices: [AndroidDevice], avds: [String]) -> [AndroidDevice] {
        let running = Set(devices.compactMap(\.avd))
        return devices.filter { $0.avd == nil } + devices.filter { $0.avd != nil }
            + avds.filter { !running.contains($0) }.map { AndroidDevice(avd: $0, serial: nil, state: .off) }
    }

    /// Reads `adb devices -l`; `avdName` asks a running emulator for its name.
    static func parse(devices output: String, avdName: (String) -> String?) -> [AndroidDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("*"), !line.hasPrefix("List of") else { return nil }
            let state: State
            switch fields[1] {
            case "device": state = .ready
            case "unauthorized", "authorizing": state = .unauthorized
            case "offline", "connecting", "recovery", "sideload", "bootloader": state = .offline
            default: return nil
            }
            if fields[0].hasPrefix("emulator-"), let name = avdName(fields[0]) {
                return AndroidDevice(avd: name, serial: fields[0], state: state)
            }
            let model = fields.first { $0.hasPrefix("model:") }?.dropFirst(6).replacingOccurrences(of: "_", with: " ")
            return AndroidDevice(serial: fields[0], model: model, state: state)
        }
    }

    /// `emu avd name` answers with the name and then "OK".
    static func parse(avdName output: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.last == "OK", lines.count > 1, !lines[0].isEmpty else { return nil }
        return lines[0]
    }

    /// `emulator -list-avds`, without the log lines some versions print before the names.
    static func parse(avds output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) } }
    }

    /// The device to use for a saved choice: that one, else something already running, else any
    /// virtual device.
    public static func choose(_ id: String?, from devices: [AndroidDevice]) -> AndroidDevice? {
        devices.first { $0.id == id } ?? devices.first { $0.state == .ready } ?? devices.first { $0.state == .off }
    }
}
