//
//  IOSDeviceService.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import AppKit
import Darwin
import Foundation

struct IOSDeviceServiceError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Finds iPhones and iPads on USB and starts or stops their Remote Virtual Interface (`rvictl`).
protocol IOSDeviceServicing: AnyObject {
    /// Completion runs on the main queue. Without `includeDetails`, an unchanged USB list returns `previous`
    /// as is, so a background poll costs one usbmuxd round trip and no devicectl launch.
    func refresh(previous: IOSDeviceInventory?, includeDetails: Bool, completion: @escaping (IOSDeviceInventory) -> Void)
    /// Starts the device's `rviN` interface; completes with its name on the main queue.
    func startRemoteInterface(for device: IOSDevice, completion: @escaping (Result<String, IOSDeviceServiceError>) -> Void)
    func stopRemoteInterface(udid: String)
}


/// The commands and sockets the service touches, swappable in tests.
struct IOSDeviceToolEnvironment {
    var usbDeviceSerials: () throws -> [String]
    /// devicectl's path, or nil without Xcode. Never xcrun: without developer tools it pops up an install prompt.
    var devicectlPath: () -> String?
    var runTool: (_ executable: String, _ arguments: [String]) -> IOSDeviceToolOutput
    var isExecutable: (_ path: String) -> Bool
    var interfaceExists: (_ name: String) -> Bool
    /// The rvi interfaces on this Mac now, whichever device they belong to.
    var remoteInterfaceNames: () -> Set<String>

    static let live = IOSDeviceToolEnvironment(
        usbDeviceSerials: { try USBMuxClient.usbDeviceSerials() },
        devicectlPath: { IOSDeviceService.locateDevicectl() },
        runTool: { IOSDeviceToolRunner.run($0, arguments: $1) },
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        interfaceExists: { if_nametoindex($0) != 0 },
        remoteInterfaceNames: { IOSDeviceService.currentRemoteInterfaceNames() }
    )
}

struct IOSDeviceToolOutput: Equatable {
    var status: Int32
    var standardOutput: Data
    var standardError: String
}

final class IOSDeviceService: IOSDeviceServicing {
    /// Shared by the device monitor and every Device page, so one place knows which rvi interfaces it started.
    static let shared = IOSDeviceService()
    /// CoreDevice's own copy, installed with Xcode's device support; Xcode.app carries another.
    static let coreDeviceDevicectlPath = "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl"
    static let xcodeBundleIdentifier = "com.apple.dt.Xcode"
    /// Installed with Xcode's device support (MobileDeviceDevelopment), the first time Xcode opens.
    static let rvictlPath = "/Library/Apple/usr/bin/rvictl"

    private let queue = DispatchQueue(label: "com.proxyman.tcpviewer.IOSDeviceService", qos: .userInitiated)
    private let environment: IOSDeviceToolEnvironment
    private let callbackQueue: DispatchQueue
    /// The rvi interface started for each device by UDID; read and written only on `queue`.
    private var startedInterfaces: [String: String] = [:]

    init(environment: IOSDeviceToolEnvironment = .live, callbackQueue: DispatchQueue = .main) {
        self.environment = environment
        self.callbackQueue = callbackQueue
    }

    func refresh(previous: IOSDeviceInventory?, includeDetails: Bool, completion: @escaping (IOSDeviceInventory) -> Void) {
        queue.async { [environment, callbackQueue] in
            let inventory = Self.readInventory(environment: environment, previous: previous, includeDetails: includeDetails)
            callbackQueue.async { completion(inventory) }
        }
    }

    // rvictl -s makes a new rviN on every call, so a device that still has the one started here reuses it,
    // and one that doesn't first loses any left over from an earlier run.
    func startRemoteInterface(for device: IOSDevice, completion: @escaping (Result<String, IOSDeviceServiceError>) -> Void) {
        queue.async { [self] in
            let result: Result<String, IOSDeviceServiceError>
            if let existing = startedInterfaces[device.udid], environment.interfaceExists(existing) {
                result = .success(existing)
            } else {
                Self.clearInterfaces(udid: device.udid, environment: environment)
                result = Self.startInterface(for: device, environment: environment)
                startedInterfaces[device.udid] = try? result.get()
            }
            callbackQueue.async { completion(result) }
        }
    }

    func stopRemoteInterface(udid: String) {
        queue.async { [self] in
            startedInterfaces[udid] = nil
            Self.clearInterfaces(udid: udid, environment: environment)
        }
    }

    /// Removes every rvi interface this app started; blocks, for quitting.
    func stopAllRemoteInterfaces() {
        queue.sync {
            for udid in startedInterfaces.keys {
                Self.clearInterfaces(udid: udid, environment: environment)
            }
            startedInterfaces = [:]
        }
    }

    // MARK: Blocking work on the service queue

    // USB devices from usbmuxd, their details from CoreDevice: devicectl reports a cabled device as
    // "localNetwork" when its tunnel runs over Wi-Fi, so only usbmuxd says what's on the cable.
    static func readInventory(
        environment: IOSDeviceToolEnvironment,
        previous: IOSDeviceInventory? = nil,
        includeDetails: Bool = true
    ) -> IOSDeviceInventory {
        let usbSerials = (try? environment.usbDeviceSerials()) ?? []
        // A device still waiting for Trust gets details every time: trusting changes nothing on USB.
        if !includeDetails, let previous, previous.tools == .ready, previous.usbSerials == usbSerials,
           previous.devices.allSatisfy(\.isPaired) {
            return previous
        }
        guard let devicectl = environment.devicectlPath() else {
            return IOSDeviceInventory(tools: .xcodeMissing, devices: IOSDeviceCatalog.devices(usbSerials: usbSerials, devicectlJSON: nil),
                                      usbSerials: usbSerials)
        }
        // Nothing on USB: skip launching devicectl, only whether Xcode's tools are there matters.
        let json: Data?
        if usbSerials.isEmpty {
            json = nil
        } else {
            let listing = environment.runTool(devicectl, ["list", "devices", "--quiet", "--timeout", "10", "--json-output", "-"])
            // A failed listing says nothing about trust: report it, keeping the names already known.
            guard listing.status == 0, IOSDeviceCatalog.isValidListing(listing.standardOutput) else {
                return IOSDeviceInventory(
                    tools: .devicectlFailed(IOSDeviceCatalog.failureMessage(listing)),
                    devices: IOSDeviceCatalog.devices(usbSerials: usbSerials, known: previous?.devices ?? []),
                    usbSerials: usbSerials
                )
            }
            json = listing.standardOutput
        }
        let tools: IOSDeviceInventory.Tools = environment.isExecutable(rvictlPath) ? .ready : .xcodeNotSetUp
        return IOSDeviceInventory(tools: tools, devices: IOSDeviceCatalog.devices(usbSerials: usbSerials, devicectlJSON: json),
                                  usbSerials: usbSerials)
    }

    // rvictl -x removes one of the device's rviN per call and reports success even when none is left,
    // so repeat while the count of rvi interfaces still drops.
    static func clearInterfaces(udid: String, environment: IOSDeviceToolEnvironment) {
        for _ in 0..<8 {
            let before = environment.remoteInterfaceNames().count
            guard before > 0 else { return }
            _ = environment.runTool(rvictlPath, ["-x", udid])
            guard environment.remoteInterfaceNames().count < before else { return }
        }
    }

    static func currentRemoteInterfaceNames() -> Set<String> {
        guard let list = if_nameindex() else { return [] }
        defer { if_freenameindex(list) }
        var names = Set<String>()
        var cursor = list
        while cursor.pointee.if_index != 0 {
            if let pointer = cursor.pointee.if_name {
                let name = String(cString: pointer)
                if name.hasPrefix("rvi") { names.insert(name) }
            }
            cursor = cursor.advanced(by: 1)
        }
        return names
    }

    static func locateDevicectl() -> String? {
        let fileManager = FileManager.default
        if fileManager.isExecutableFile(atPath: coreDeviceDevicectlPath) { return coreDeviceDevicectlPath }
        // Any installed Xcode, wherever it lives (Xcode-beta.app, a custom folder).
        let xcodes = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: xcodeBundleIdentifier)
        return xcodes
            .map { $0.appendingPathComponent("Contents/Developer/usr/bin/devicectl").path }
            .first { fileManager.isExecutableFile(atPath: $0) }
    }

    private static func startInterface(for device: IOSDevice, environment: IOSDeviceToolEnvironment) -> Result<String, IOSDeviceServiceError> {
        let output = environment.runTool(rvictlPath, ["-s", device.udid])
        let text = String(decoding: output.standardOutput, as: UTF8.self) + output.standardError
        guard let name = IOSDeviceCatalog.remoteInterfaceName(fromRVICtlOutput: text) else {
            // rvictl prints nothing when usbmuxd doesn't hold the device on USB (it dropped the cable link).
            return .failure(IOSDeviceServiceError(
                message: "\(device.name) didn't start its capture interface. Unplug it, plug it back in and unlock it, then try again."
            ))
        }
        // The interface shows up a moment after rvictl returns.
        for _ in 0..<30 where !environment.interfaceExists(name) {
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard environment.interfaceExists(name) else {
            return .failure(IOSDeviceServiceError(message: "\(name) didn't appear on this Mac. Unplug \(device.name), plug it back in, then try again."))
        }
        return .success(name)
    }
}

/// Pure parsing for the service: devicectl's JSON, usbmuxd's plist and rvictl's output.
enum IOSDeviceCatalog {
    private struct Listing: Decodable {
        struct Result: Decodable { let devices: [Device] }
        struct Device: Decodable {
            struct Hardware: Decodable {
                let udid: String?
                let platform: String?
                let deviceType: String?
                let marketingName: String?
                let reality: String?
            }
            struct Properties: Decodable {
                let name: String?
                let osVersionNumber: String?
                let developerModeStatus: String?
            }
            struct Connection: Decodable {
                let pairingState: String?
            }
            let hardwareProperties: Hardware?
            let deviceProperties: Properties?
            let connectionProperties: Connection?
        }
        let result: Result
    }

    // One device per USB serial, with what devicectl knows; one it doesn't know hasn't trusted this Mac yet.
    static func devices(usbSerials: [String], devicectlJSON: Data?) -> [IOSDevice] {
        let listed = devicectlJSON.flatMap { try? JSONDecoder().decode(Listing.self, from: $0) }?.result.devices ?? []
        var seen = Set<String>()
        return usbSerials.compactMap { serial in
            let key = serial.uppercased()
            guard seen.insert(key).inserted else { return nil }
            let match = listed.first { device in
                device.hardwareProperties?.reality != "simulated" && device.hardwareProperties?.udid?.uppercased() == key
            }
            guard let match else {
                return IOSDevice(udid: serial, name: "iPhone or iPad", modelName: nil, isIPad: false, osVersion: nil,
                                 developerMode: .unknown, isPaired: false)
            }
            if let platform = match.hardwareProperties?.platform, platform != "iOS" { return nil }
            let developerMode: IOSDevice.DeveloperMode = switch match.deviceProperties?.developerModeStatus {
            case "enabled": .enabled
            case "disabled": .disabled
            default: .unknown
            }
            return IOSDevice(
                udid: match.hardwareProperties?.udid ?? serial,
                name: match.deviceProperties?.name ?? match.hardwareProperties?.marketingName ?? "iPhone",
                modelName: match.hardwareProperties?.marketingName,
                isIPad: match.hardwareProperties?.deviceType == "iPad",
                osVersion: match.deviceProperties?.osVersionNumber,
                developerMode: developerMode,
                isPaired: match.connectionProperties?.pairingState == "paired"
            )
        }
    }

    static func isValidListing(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Listing.self, from: data)) != nil
    }

    /// devicectl's own words for why it failed, or its exit status.
    static func failureMessage(_ output: IOSDeviceToolOutput) -> String {
        let firstLine = output.standardError.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        if let firstLine, !firstLine.isEmpty { return firstLine }
        return "devicectl exited with status \(output.status)"
    }

    // USB devices with what an earlier listing knew about them; unknown ones as untrusted placeholders.
    static func devices(usbSerials: [String], known: [IOSDevice]) -> [IOSDevice] {
        let knownByUDID = Dictionary(known.map { ($0.udid.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let placeholders = devices(usbSerials: usbSerials, devicectlJSON: nil)
        return placeholders.map { knownByUDID[$0.udid.uppercased()] ?? $0 }
    }

    /// usbmuxd's ListDevices reply lists each device once per link; keep the USB ones.
    static func usbSerials(fromListDevicesPlist data: Data) -> [String] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let devices = plist["DeviceList"] as? [[String: Any]] else { return [] }
        return devices.compactMap { entry in
            guard let properties = entry["Properties"] as? [String: Any],
                  properties["ConnectionType"] as? String == "USB" else { return nil }
            return properties["SerialNumber"] as? String
        }
    }

    /// "Starting device <udid> [SUCCEEDED] with interface rvi0" → "rvi0".
    static func remoteInterfaceName(fromRVICtlOutput output: String) -> String? {
        guard output.contains("[SUCCEEDED]"),
              let range = output.range(of: #"with interface (rvi\d+)"#, options: .regularExpression) else { return nil }
        return output[range].split(separator: " ").last.map(String.init)
    }
}

/// usbmuxd's plist protocol over `/var/run/usbmuxd`: no pairing records or privileges needed to list devices.
enum USBMuxClient {
    static let socketPath = "/var/run/usbmuxd"
    private static let headerLength = 16
    private static let plistMessageType: UInt32 = 8
    private static let maximumReplyLength = 4 * 1024 * 1024

    // Blocking, about a millisecond; a 2 s socket timeout bounds a wedged daemon.
    static func usbDeviceSerials() throws -> [String] {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw IOSDeviceServiceError(message: "Couldn't open a socket to usbmuxd.") }
        defer { Darwin.close(descriptor) }

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes.prefix(buffer.count - 1))
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { throw IOSDeviceServiceError(message: "usbmuxd isn't running.") }

        let request: [String: Any] = [
            "MessageType": "ListDevices",
            "ClientVersionString": "TCPViewer",
            "ProgName": "TCPViewer",
            "kLibUSBMuxVersion": 3,
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: request, format: .xml, options: 0)
        var message = Data()
        for field in [UInt32(headerLength + body.count), 1, plistMessageType, 1] {
            withUnsafeBytes(of: field.littleEndian) { message.append(contentsOf: $0) }
        }
        message.append(body)
        try write(message, to: descriptor)

        let header = try read(count: headerLength, from: descriptor)
        let length = Int(header.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) })
        guard length >= headerLength, length <= maximumReplyLength else {
            throw IOSDeviceServiceError(message: "usbmuxd sent an unexpected reply.")
        }
        return IOSDeviceCatalog.usbSerials(fromListDevicesPlist: try read(count: length - headerLength, from: descriptor))
    }

    private static func write(_ data: Data, to descriptor: Int32) throws {
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { Darwin.send(descriptor, $0.baseAddress!.advanced(by: sent), data.count - sent, 0) }
            guard count > 0 else { throw IOSDeviceServiceError(message: "Couldn't ask usbmuxd for devices.") }
            sent += count
        }
    }

    private static func read(count: Int, from descriptor: Int32) throws -> Data {
        var data = Data(count: count)
        var received = 0
        while received < count {
            let chunk = data.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress!.advanced(by: received), count - received, 0) }
            guard chunk > 0 else { throw IOSDeviceServiceError(message: "usbmuxd closed the connection.") }
            received += chunk
        }
        return data
    }
}

/// Runs a developer tool and collects its output; stderr drains on its own queue so neither pipe can fill up.
enum IOSDeviceToolRunner {
    private static let stderrQueue = DispatchQueue(label: "com.proxyman.tcpviewer.IOSDeviceToolRunner.stderr")

    static func run(_ executable: String, arguments: [String]) -> IOSDeviceToolOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return IOSDeviceToolOutput(status: -1, standardOutput: Data(), standardError: error.localizedDescription)
        }

        var errorData = Data()
        let errorDone = DispatchSemaphore(value: 0)
        stderrQueue.async {
            errorData = error.fileHandleForReading.readDataToEndOfFile()
            errorDone.signal()
        }
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        errorDone.wait()
        process.waitUntilExit()
        return IOSDeviceToolOutput(
            status: process.terminationStatus,
            standardOutput: outputData,
            standardError: String(decoding: errorData, as: UTF8.self)
        )
    }
}
