//
//  AndroidDeviceService.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Darwin
import Foundation
import PcapPlusPlusCore

struct AndroidDeviceServiceError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Finds Android devices through adb and streams their traffic from `tcpdump` running on the device.
protocol AndroidDeviceServicing: AnyObject {
    /// Completion runs on the main queue. `startsServer` starts adb's server when it isn't running, which only
    /// the Device page asks for: a background poll never launches a daemon.
    func refresh(startsServer: Bool, completion: @escaping (AndroidDeviceInventory) -> Void)
    /// Gets root on the device, checks for tcpdump, then streams its pcap. `onEnd` runs on the main queue when the
    /// stream ends without `stop()` (unplugged, tcpdump failed), with what went wrong.
    func startCapture(
        for device: AndroidDevice,
        onEnd: @escaping (String) -> Void,
        completion: @escaping (Result<AndroidCaptureProcess, AndroidDeviceServiceError>) -> Void
    )
}

/// One device's tcpdump, streamed through `adb shell`: `output` carries its pcap, and `stop()` ends it.
final class AndroidCaptureProcess {
    let output: FileHandle
    private let stopHandler: () -> Void

    init(output: FileHandle, stop: @escaping () -> Void) {
        self.output = output
        self.stopHandler = stop
    }

    func stop() {
        stopHandler()
    }
}

/// The commands and sockets the service touches, swappable in tests.
struct AndroidDeviceToolEnvironment {
    var adbPath: () -> String?
    /// The adb server's `host:devices-l` reply, or nil when no server is running.
    var serverDeviceList: () -> String?
    var runTool: (_ executable: String, _ arguments: [String], _ timeout: TimeInterval?) -> DeviceToolOutput
    /// Launches the streaming adb; the end handler gets adb's stderr when it ends without being stopped.
    var launchCapture: (_ executable: String, _ arguments: [String], _ onEnd: @escaping (String) -> Void) throws -> AndroidCaptureProcess

    static let live = AndroidDeviceToolEnvironment(
        adbPath: { AndroidDeviceService.locateADB() },
        serverDeviceList: { ADBServerClient.deviceList() },
        runTool: { DeviceToolRunner.run($0, arguments: $1, timeout: $2) },
        launchCapture: { try AndroidCaptureLauncher.launch($0, arguments: $1, onEnd: $2) }
    )
}

final class AndroidDeviceService: AndroidDeviceServicing {
    /// Shared by the device monitor and every Device page, so each device is probed once.
    static let shared = AndroidDeviceService()

    private let queue = DispatchQueue(label: "com.proxyman.tcpviewer.AndroidDeviceService", qos: .userInitiated)
    private let environment: AndroidDeviceToolEnvironment
    private let callbackQueue: DispatchQueue
    /// What a device's one-time check found, by serial and adb transport (a reconnect gets a new transport);
    /// read and written only on `queue`.
    private var probes: [String: AndroidDeviceProbe] = [:]

    init(environment: AndroidDeviceToolEnvironment = .live, callbackQueue: DispatchQueue = .main) {
        self.environment = environment
        self.callbackQueue = callbackQueue
    }

    func refresh(startsServer: Bool, completion: @escaping (AndroidDeviceInventory) -> Void) {
        queue.async { [self] in
            let inventory = readInventory(startsServer: startsServer)
            callbackQueue.async { completion(inventory) }
        }
    }

    func startCapture(
        for device: AndroidDevice,
        onEnd: @escaping (String) -> Void,
        completion: @escaping (Result<AndroidCaptureProcess, AndroidDeviceServiceError>) -> Void
    ) {
        queue.async { [environment, callbackQueue] in
            let result = Self.launchCapture(for: device, environment: environment) { message in
                callbackQueue.async { onEnd(message) }
            }
            callbackQueue.async { completion(result) }
        }
    }

    // MARK: Blocking work on the service queue

    // A poll is one round trip to the adb server; a device adb hasn't seen on this transport gets one `adb shell`.
    private func readInventory(startsServer: Bool) -> AndroidDeviceInventory {
        guard let adb = environment.adbPath() else { return AndroidDeviceInventory(tools: .adbMissing, devices: []) }
        var listing = environment.serverDeviceList()
        if listing == nil, startsServer {
            _ = environment.runTool(adb, ["start-server"], 15)
            listing = environment.serverDeviceList()
        }
        guard let listing else { return AndroidDeviceInventory(tools: .serverNotRunning, devices: []) }

        let entries = AndroidDeviceCatalog.entries(fromDevicesList: listing)
        let liveKeys = Set(entries.map(\.probeKey))
        probes = probes.filter { liveKeys.contains($0.key) }
        let devices = entries.map { entry -> AndroidDevice in
            guard entry.device.connectionState == .ready else { return entry.device }
            let probe = probes[entry.probeKey] ?? {
                let output = environment.runTool(adb, ["-s", entry.device.serial, "shell", AndroidDeviceCatalog.probeScript], 10)
                let probe = output.status == 0 ? AndroidDeviceCatalog.probe(fromOutput: output.text) : AndroidDeviceProbe()
                probes[entry.probeKey] = probe
                return probe
            }()
            return probe.applied(to: entry.device)
        }
        return AndroidDeviceInventory(tools: .ready, devices: devices)
    }

    // Root first (tcpdump can't open "any" without it), then tcpdump itself, then the stream.
    static func launchCapture(
        for device: AndroidDevice,
        environment: AndroidDeviceToolEnvironment,
        onEnd: @escaping (String) -> Void
    ) -> Result<AndroidCaptureProcess, AndroidDeviceServiceError> {
        guard let adb = environment.adbPath() else {
            return .failure(AndroidDeviceServiceError(message: "adb isn't installed. Install Android's platform tools, then try again."))
        }
        let shell = { (command: String, timeout: TimeInterval) in
            environment.runTool(adb, ["-s", device.serial, "shell", command], timeout)
        }
        guard let root = AndroidRootCommand.allCases.first(where: { root in
            guard root != .adbd || device.rootAccess == .adbd else { return false }
            let output = shell(root.wrapping("id -u"), root.timeout)
            return output.status == 0 && output.text.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
        }) else {
            return .failure(AndroidDeviceServiceError(message: """
                \(device.name) didn't give TCP Viewer root access. Use an emulator with a Google APIs image, or a \
                rooted phone, and tap Grant if it asks.
                """))
        }
        let tcpdump = shell(root.wrapping("command -v tcpdump"), 10).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tcpdump.isEmpty else {
            return .failure(AndroidDeviceServiceError(message: "\(device.name) has no tcpdump, which TCP Viewer needs to capture its traffic."))
        }
        do {
            let arguments = ["-s", device.serial, "shell", "-T", root.wrapping(AndroidDeviceCatalog.captureScript)]
            return .success(try environment.launchCapture(adb, arguments) { stderr in
                onEnd(AndroidDeviceCatalog.endMessage(stderr: stderr, deviceName: device.name))
            })
        } catch {
            return .failure(AndroidDeviceServiceError(message: "adb didn't start: \(error.localizedDescription)"))
        }
    }

    /// adb in Android Studio's SDK, the SDK a shell named, or Homebrew's platform tools.
    static func locateADB(environment: [String: String] = ProcessInfo.processInfo.environment,
                          isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let sdkRoots = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]].compactMap { $0 }
            + [NSHomeDirectory() + "/Library/Android/sdk"]
        let candidates = sdkRoots.map { $0 + "/platform-tools/adb" } + ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
        return candidates.first(where: isExecutable)
    }
}

/// How a command on the device gets root, tried in this order when capture starts.
enum AndroidRootCommand: CaseIterable {
    /// adbd already runs as root (`adb root`).
    case adbd
    /// Magisk and most rooted phones; it may ask the user to tap Grant, so it waits longer.
    case suCommand
    /// The emulator's and userdebug builds' own su, which takes a uid instead of `-c`.
    case suUID

    var timeout: TimeInterval { self == .suCommand ? 30 : 10 }

    /// The command line `adb shell` runs; `script` must not contain single quotes.
    func wrapping(_ script: String) -> String {
        switch self {
        case .adbd: "sh -c '\(script)'"
        case .suCommand: "su -c '\(script)'"
        case .suUID: "su 0 sh -c '\(script)'"
        }
    }
}

/// What one `adb shell` check found on a device.
struct AndroidDeviceProbe: Equatable {
    var userID: String?
    var osVersion: String?
    var emulatorName: String?
    var deviceName: String?
    var hasSU = false

    // The emulator's AVD name, then the name the user gave the phone, then its model.
    func applied(to device: AndroidDevice) -> AndroidDevice {
        var device = device
        if let name = emulatorName ?? deviceName { device.name = name }
        device.osVersion = osVersion
        if userID == nil {
            device.rootAccess = .unknown
        } else if userID == "0" {
            device.rootAccess = .adbd
        } else {
            device.rootAccess = hasSU ? .su : .none
        }
        return device
    }
}

/// Pure parsing for the service: adb's device list, the probe's output, and the capture's commands.
enum AndroidDeviceCatalog {
    struct Entry: Equatable {
        var device: AndroidDevice
        var transportID: String?
        var probeKey: String { "\(device.serial)#\(transportID ?? "")" }
    }

    /// Prints one `key=value` line per fact; runs as the shell user, so it never asks for root.
    static let probeScript = """
        echo "uid=$(id -u)"; echo "release=$(getprop ro.build.version.release)"; \
        echo "avd=$(getprop ro.boot.qemu.avd_name)"; echo "name=$(settings get global device_name)"; \
        echo "su=$(command -v su)"
        """

    /// tcpdump on every interface, writing pcap to stdout packet by packet. adb leaves a command running when it
    /// goes away, so the shell reads stdin and stops tcpdump when it closes; a watcher ends the shell (and so
    /// the adb session) when tcpdump exits first, such as when it can't capture.
    static let captureScript = """
        tcpdump -i any -U -s 0 -w - & p=$!; \
        (while kill -0 $p; do sleep 1; done; kill $$) </dev/null >/dev/null 2>&1 & \
        read x; kill $p
        """

    // "emulator-5554  device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1"
    static func entries(fromDevicesList text: String) -> [Entry] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard fields.count >= 2 else { return nil }
            let properties = Dictionary(fields.dropFirst(2).compactMap { field -> (String, String)? in
                guard let colon = field.firstIndex(of: ":") else { return nil }
                return (String(field[..<colon]), String(field[field.index(after: colon)...]))
            }, uniquingKeysWith: { first, _ in first })
            let state: AndroidDevice.ConnectionState = switch fields[1] {
            case "device": .ready
            case "unauthorized": .unauthorized
            case "offline": .offline
            case "no": .other("no permissions")
            default: .other(fields[1])
            }
            let model = properties["model"].map { $0.replacingOccurrences(of: "_", with: " ") }
            let device = AndroidDevice(
                serial: fields[0], connectionState: state, isUSB: properties["usb"] != nil,
                name: model ?? (fields[0].hasPrefix("emulator-") ? "Android Emulator" : "Android Device"), model: model
            )
            return Entry(device: device, transportID: properties["transport_id"])
        }
    }

    static func probe(fromOutput text: String) -> AndroidDeviceProbe {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, value != "null" { values[String(line[..<equals])] = value }
        }
        return AndroidDeviceProbe(
            userID: values["uid"],
            osVersion: values["release"],
            emulatorName: values["avd"]?.replacingOccurrences(of: "_", with: " "),
            deviceName: values["name"],
            hasSU: values["su"] != nil
        )
    }

    // tcpdump's own error when it has one; its banner and counters aren't errors.
    static func endMessage(stderr: String, deviceName: String) -> String {
        let noise = ["WARNING", "(Promiscuous", "listening on", "packets captured", "packets received", "packets dropped"]
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in !line.isEmpty && !noise.contains { line.contains($0) } }
        guard !lines.isEmpty else { return "\(deviceName) stopped sending its traffic. Check that it's still connected." }
        return lines.suffix(3).joined(separator: " ")
    }
}

/// The adb server's own protocol on 127.0.0.1:5037: a hex length, the request, then OKAY or FAIL.
enum ADBServerClient {
    static let port: UInt16 = 5037
    private static let maximumReplyLength = 1 << 20

    /// `host:devices-l` without launching adb; nil when the server isn't running.
    static func deviceList() -> String? {
        guard let descriptor = LocalSocket.make(family: AF_INET) else { return nil }
        defer { Darwin.close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        let request = "host:devices-l"
        do {
            try LocalSocket.write(Data((String(format: "%04x", request.utf8.count) + request).utf8), to: descriptor)
            guard try LocalSocket.read(count: 4, from: descriptor) == Data("OKAY".utf8) else { return nil }
            let lengthText = String(decoding: try LocalSocket.read(count: 4, from: descriptor), as: UTF8.self)
            guard let length = Int(lengthText, radix: 16), length <= maximumReplyLength else { return nil }
            return length == 0 ? "" : String(decoding: try LocalSocket.read(count: length, from: descriptor), as: UTF8.self)
        } catch {
            return nil
        }
    }
}

/// Starts the streaming `adb shell` with its own pipes: stdout is the pcap, stdin stays open until stop.
enum AndroidCaptureLauncher {
    /// adb gets this long to end after its input closes before it's terminated.
    private static let stopGrace: TimeInterval = 3
    private static let stderrLimit = 4 * 1024
    /// Its own queue: the stderr queue is busy draining until adb exits.
    private static let stopQueue = DispatchQueue(label: "com.proxyman.tcpviewer.AndroidCaptureLauncher.stop")

    static func launch(_ executable: String, arguments: [String], onEnd: @escaping (String) -> Void) throws -> AndroidCaptureProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error

        // Only the last few KB of stderr are kept: tcpdump's error, if it has one.
        let errorQueue = DispatchQueue(label: "com.proxyman.tcpviewer.AndroidCaptureLauncher.stderr")
        let state = Protected(LaunchState())
        errorQueue.async {
            while case let chunk = error.fileHandleForReading.availableData, !chunk.isEmpty {
                state.write { $0.errorTail = ($0.errorTail + chunk).suffix(stderrLimit) }
            }
        }
        process.terminationHandler = { _ in
            // stderr closes as adb exits; read the tail after the drain has caught up.
            errorQueue.async {
                let ended = state.write { state -> (stopped: Bool, stderr: String) in
                    (state.isStopping, String(decoding: state.errorTail, as: UTF8.self))
                }
                if !ended.stopped { onEnd(ended.stderr) }
            }
        }
        try process.run()

        return AndroidCaptureProcess(output: output.fileHandleForReading) {
            let alreadyStopping = state.write { state -> Bool in
                defer { state.isStopping = true }
                return state.isStopping
            }
            guard !alreadyStopping else { return }
            try? input.fileHandleForWriting.close()
            stopQueue.asyncAfter(deadline: .now() + stopGrace) {
                if process.isRunning { process.terminate() }
            }
        }
    }

    private struct LaunchState {
        var errorTail = Data()
        var isStopping = false
    }
}
