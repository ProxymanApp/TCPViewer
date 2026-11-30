//
//  AndroidDeviceServiceTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import TCPViewer

/// adb's device list, the one-time probe, root and the tcpdump command, with adb faked out.
struct AndroidDeviceServiceTests {
    private static let adb = "/sdk/platform-tools/adb"
    private static let devicesList = """
        emulator-5554          device product:sdk_gphone64_arm64 model:sdk_gphone64_arm64 device:emu64a transport_id:1
        R58M123ABC             device usb:1-1 product:panther model:Pixel_7 device:panther transport_id:2
        0A1B2C3D               unauthorized usb:1-2 transport_id:3
        192.168.1.20:5555      device product:oriole model:Pixel_6 device:oriole transport_id:4

        """

    @Test func devicesListGivesStateCableAndModel() {
        let entries = AndroidDeviceCatalog.entries(fromDevicesList: Self.devicesList)
        #expect(entries.map(\.device.serial) == ["emulator-5554", "R58M123ABC", "0A1B2C3D", "192.168.1.20:5555"])
        #expect(entries.map(\.device.connectionState) == [.ready, .ready, .unauthorized, .ready])
        #expect(entries.map(\.device.isUSB) == [false, true, true, false])
        #expect(entries[1].device.name == "Pixel 7")
        #expect(entries[2].device.name == "Android Device")
        #expect(entries.map(\.transportID) == ["1", "2", "3", "4"])
        #expect(entries[0].device.interfaceID == "adb:emulator-5554")
    }

    @Test func issuesComeInTheOrderTheGuideFixesThem() {
        let entries = AndroidDeviceCatalog.entries(fromDevicesList: Self.devicesList).map(\.device)
        var emulator = entries[0]
        #expect(AndroidDeviceIssue.issue(for: emulator) == nil)
        emulator.rootAccess = .none
        #expect(AndroidDeviceIssue.issue(for: emulator) == .needsRoot)
        #expect(AndroidDeviceIssue.issue(for: entries[2]) == .unauthorized)
        #expect(AndroidDeviceIssue.issue(for: entries[3]) == .wireless)
    }

    @Test func probeNamesTheEmulatorAndFindsRoot() {
        let emulator = AndroidDeviceCatalog.probe(fromOutput: "uid=2000\nrelease=16\navd=Pixel_10_Pro_2\nname=sdk_gphone64_arm64\nsu=/system/xbin/su\n")
        let device = emulator.applied(to: AndroidDeviceCatalog.entries(fromDevicesList: Self.devicesList)[0].device)
        #expect(device.name == "Pixel 10 Pro 2")
        #expect(device.osVersion == "16")
        #expect(device.rootAccess == .su)

        let phone = AndroidDeviceCatalog.probe(fromOutput: "uid=2000\nrelease=15\navd=\nname=Test Pixel\nsu=\n")
        let stock = phone.applied(to: AndroidDeviceCatalog.entries(fromDevicesList: Self.devicesList)[1].device)
        #expect(stock.name == "Test Pixel")
        #expect(stock.rootAccess == .none)

        #expect(AndroidDeviceCatalog.probe(fromOutput: "uid=0\nname=null\n").applied(to: stock).rootAccess == .adbd)
    }

    // A background poll never starts adb's server; the Device page does.
    @Test func serverStartsOnlyWhenThePageAsks() {
        var running = false
        var commands: [[String]] = []
        var environment = Self.environment(list: { running ? "" : nil })
        environment.runTool = { _, arguments, _ in
            commands.append(arguments)
            if arguments == ["start-server"] { running = true }
            return DeviceToolOutput(status: 0, standardOutput: Data(), standardError: "")
        }
        let service = AndroidDeviceService(environment: environment, callbackQueue: DispatchQueue(label: "AndroidDeviceServiceTests"))

        #expect(Self.read(service, startsServer: false) == AndroidDeviceInventory(tools: .serverNotRunning, devices: []))
        #expect(commands.isEmpty)
        #expect(Self.read(service, startsServer: true) == AndroidDeviceInventory(tools: .ready, devices: []))
        #expect(commands == [["start-server"]])
    }

    @Test func missingADBSaysSo() {
        var environment = Self.environment(list: { "" })
        environment.adbPath = { nil }
        let service = AndroidDeviceService(environment: environment, callbackQueue: DispatchQueue(label: "AndroidDeviceServiceTests"))
        #expect(Self.read(service, startsServer: true).tools == .adbMissing)
    }

    // Each device is probed once per adb transport; unauthorized ones can't run anything yet.
    @Test func eachDeviceIsProbedOncePerConnection() {
        var probed: [String] = []
        var list = "emulator-5554 device transport_id:1\n0A1B2C3D unauthorized usb:1-2 transport_id:3\n"
        var environment = Self.environment(list: { list })
        environment.runTool = { _, arguments, _ in
            probed.append(arguments[1])
            return DeviceToolOutput(status: 0, standardOutput: Data("uid=2000\navd=Pixel_9\nsu=/system/xbin/su\n".utf8), standardError: "")
        }
        let service = AndroidDeviceService(environment: environment, callbackQueue: DispatchQueue(label: "AndroidDeviceServiceTests"))

        let first = Self.read(service, startsServer: false)
        _ = Self.read(service, startsServer: false)
        #expect(probed == ["emulator-5554"])
        #expect(first.devices.map(\.name) == ["Pixel 9", "Android Device"])

        list = "emulator-5554 device transport_id:7\n"
        _ = Self.read(service, startsServer: false)
        #expect(probed == ["emulator-5554", "emulator-5554"])
    }

    // The emulator's su takes a uid, not -c: root comes from `su 0`, then the stream runs under it.
    @Test func captureFindsRootThenStreamsTCPDump() throws {
        var shellCommands: [String] = []
        var launched: [String] = []
        var environment = Self.environment(list: { "" })
        environment.runTool = { _, arguments, _ in
            let command = arguments.last ?? ""
            shellCommands.append(command)
            let output = switch command {
            case "su 0 sh -c 'id -u'": "0\n"
            case "su 0 sh -c 'command -v tcpdump'": "/system/bin/tcpdump\n"
            default: "su: invalid uid/gid '-c'\n"
            }
            return DeviceToolOutput(status: output.hasPrefix("su:") ? 1 : 0, standardOutput: Data(output.utf8), standardError: "")
        }
        environment.launchCapture = { _, arguments, _ in
            launched = arguments
            return AndroidCaptureProcess(output: Pipe().fileHandleForReading, stop: {})
        }
        let device = Self.emulator(rootAccess: .su)

        let result = AndroidDeviceService.launchCapture(for: device, environment: environment) { _ in }
        #expect((try? result.get()) != nil)
        #expect(shellCommands == ["su -c 'id -u'", "su 0 sh -c 'id -u'", "su 0 sh -c 'command -v tcpdump'"])
        #expect(launched.prefix(4) == ["-s", "emulator-5554", "shell", "-T"])
        #expect(launched.last == "su 0 sh -c '\(AndroidDeviceCatalog.captureScript)'")
        #expect(!AndroidDeviceCatalog.captureScript.contains("'"))
    }

    @Test func captureWithoutRootOrTCPDumpFailsWithTheReason() {
        var environment = Self.environment(list: { "" })
        environment.runTool = { _, _, _ in DeviceToolOutput(status: 1, standardOutput: Data(), standardError: "su: not found") }
        let noRoot = AndroidDeviceService.launchCapture(for: Self.emulator(rootAccess: .su), environment: environment) { _ in }
        #expect(noRoot.failureMessage?.contains("root access") == true)

        environment.runTool = { _, arguments, _ in
            let isRootCheck = arguments.last == "sh -c 'id -u'"
            return DeviceToolOutput(status: 0, standardOutput: Data((isRootCheck ? "0\n" : "").utf8), standardError: "")
        }
        let noTCPDump = AndroidDeviceService.launchCapture(for: Self.emulator(rootAccess: .adbd), environment: environment) { _ in }
        #expect(noTCPDump.failureMessage?.contains("has no tcpdump") == true)
    }

    @Test func endMessageKeepsTCPDumpsErrorAndDropsItsBanner() {
        let banner = """
            tcpdump: WARNING: any: That device doesn't support promiscuous mode
            (Promiscuous mode not supported on the "any" device)
            tcpdump: listening on any, link-type LINUX_SLL2 (Linux cooked v2), snapshot length 262144 bytes
            12 packets captured
            """
        #expect(AndroidDeviceCatalog.endMessage(stderr: banner, deviceName: "Pixel") == "Pixel stopped sending its traffic. Check that it's still connected.")
        #expect(AndroidDeviceCatalog.endMessage(stderr: "tcpdump: any: You don't have permission to capture on that device\n", deviceName: "Pixel")
            == "tcpdump: any: You don't have permission to capture on that device")
    }

    @Test func adbIsFoundInTheSDKAShellNamesFirst() {
        let found = AndroidDeviceService.locateADB(environment: ["ANDROID_HOME": "/custom/sdk"]) { $0.hasPrefix("/custom") || $0 == "/opt/homebrew/bin/adb" }
        #expect(found == "/custom/sdk/platform-tools/adb")
        #expect(AndroidDeviceService.locateADB(environment: [:]) { $0 == "/opt/homebrew/bin/adb" } == "/opt/homebrew/bin/adb")
        #expect(AndroidDeviceService.locateADB(environment: [:]) { _ in false } == nil)
    }

    private static func emulator(rootAccess: AndroidDevice.RootAccess) -> AndroidDevice {
        AndroidDevice(serial: "emulator-5554", connectionState: .ready, isUSB: false, name: "Pixel 10 Pro 2", model: nil,
                      osVersion: "16", rootAccess: rootAccess)
    }

    private static func environment(list: @escaping () -> String?) -> AndroidDeviceToolEnvironment {
        AndroidDeviceToolEnvironment(
            adbPath: { adb },
            serverDeviceList: list,
            runTool: { _, _, _ in DeviceToolOutput(status: 0, standardOutput: Data(), standardError: "") },
            launchCapture: { _, _, _ in throw AndroidDeviceServiceError(message: "not in tests") }
        )
    }

    // The service calls back on its own queue here; wait for the reply.
    private static func read(_ service: AndroidDeviceService, startsServer: Bool) -> AndroidDeviceInventory {
        let done = DispatchSemaphore(value: 0)
        var result = AndroidDeviceInventory.empty
        service.refresh(startsServer: startsServer) { inventory in
            result = inventory
            done.signal()
        }
        done.wait()
        return result
    }
}

private extension Result where Failure == AndroidDeviceServiceError {
    var failureMessage: String? {
        if case .failure(let error) = self { error.message } else { nil }
    }
}
