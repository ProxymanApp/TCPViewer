//
//  IOSDeviceServiceTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import TCPViewer

struct IOSDeviceServiceTests {
    private static let iPhoneUDID = "00008150-0008591C2608401C"
    private static let iPadUDID = "00008103-000339903661A01E"

    // MARK: Catalog

    @Test func usbDevicesTakeTheirDetailsFromDevicectl() {
        let devices = IOSDeviceCatalog.devices(usbSerials: [Self.iPhoneUDID], devicectlJSON: Self.listing([
            Self.device(udid: Self.iPhoneUDID, name: "Test iPhone", os: "27.2.1", developerMode: "enabled"),
            Self.device(udid: Self.iPadUDID, name: "Test iPad", deviceType: "iPad", os: "27.2"),
        ]))

        // The iPad is only on Wi-Fi: it isn't listed, since capture needs the cable.
        #expect(devices == [IOSDevice(udid: Self.iPhoneUDID, name: "Test iPhone", modelName: "iPhone 17 Pro Max", isIPad: false,
                                      osVersion: "27.2.1", developerMode: .enabled, isPaired: true)])
    }

    @Test func unknownUSBDeviceHasNotTrustedThisMac() {
        let devices = IOSDeviceCatalog.devices(usbSerials: [Self.iPadUDID, Self.iPadUDID.lowercased()], devicectlJSON: Self.listing([]))

        #expect(devices.count == 1)
        #expect(devices.first?.isPaired == false)
        #expect(devices.first.map(IOSDeviceSupport.issue(for:)) == .notTrusted)
    }

    @Test func simulatorsAndOtherPlatformsAreIgnored() {
        let json = Self.listing([
            Self.device(udid: Self.iPhoneUDID, name: "Simulator", reality: "simulated"),
            Self.device(udid: Self.iPadUDID, name: "Apple TV", platform: "tvOS"),
        ])
        let devices = IOSDeviceCatalog.devices(usbSerials: [Self.iPadUDID], devicectlJSON: json)
        #expect(devices.isEmpty)
    }

    @Test func usbmuxdListKeepsOnlyUSBConnections() throws {
        let reply: [String: Any] = ["DeviceList": [
            ["DeviceID": 1, "Properties": ["ConnectionType": "Network", "SerialNumber": Self.iPadUDID]],
            ["DeviceID": 2, "Properties": ["ConnectionType": "USB", "SerialNumber": Self.iPhoneUDID]],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: reply, format: .xml, options: 0)
        #expect(IOSDeviceCatalog.usbSerials(fromListDevicesPlist: data) == [Self.iPhoneUDID])
        #expect(IOSDeviceCatalog.usbSerials(fromListDevicesPlist: Data("garbage".utf8)).isEmpty)
    }

    @Test func rvictlOutputNamesTheInterfaceOnlyOnSuccess() {
        #expect(IOSDeviceCatalog.remoteInterfaceName(fromRVICtlOutput: "\nStarting device \(Self.iPhoneUDID) [SUCCEEDED] with interface rvi0\n\n") == "rvi0")
        #expect(IOSDeviceCatalog.remoteInterfaceName(fromRVICtlOutput: "Starting device X [SUCCEEDED] with interface rvi12") == "rvi12")
        #expect(IOSDeviceCatalog.remoteInterfaceName(fromRVICtlOutput: "Starting device X [FAILED]") == nil)
        // A device usbmuxd doesn't hold on USB: rvictl prints nothing at all.
        #expect(IOSDeviceCatalog.remoteInterfaceName(fromRVICtlOutput: "") == nil)
    }

    // MARK: Support rules

    @Test func supportStartsAtIOS27AndChecksTrustFirst() {
        var device = IOSDevice(udid: "1", name: "Old", modelName: nil, isIPad: false, osVersion: "26.4",
                               developerMode: .disabled, isPaired: true)
        #expect(IOSDeviceSupport.issue(for: device) == .osTooOld(version: "26.4"))
        device.isPaired = false
        #expect(IOSDeviceSupport.issue(for: device) == .notTrusted)
        device.isPaired = true
        device.osVersion = "27.0"
        #expect(IOSDeviceSupport.issue(for: device) == .developerModeOff)
        device.developerMode = .enabled
        #expect(IOSDeviceSupport.issue(for: device) == nil)
        device.osVersion = "28.1"
        #expect(IOSDeviceSupport.issue(for: device) == nil)
    }

    // MARK: Service

    @Test func missingXcodeIsReportedWithoutRunningAnything() {
        var ranTools: [String] = []
        var environment = Self.environment(usbSerials: [Self.iPhoneUDID])
        environment.devicectlPath = { nil }
        environment.runTool = { executable, _ in
            ranTools.append(executable)
            return IOSDeviceToolOutput(status: 0, standardOutput: Data(), standardError: "")
        }

        let inventory = IOSDeviceService.readInventory(environment: environment)

        #expect(inventory.tools == .xcodeMissing)
        #expect(ranTools.isEmpty)
        #expect(inventory.devices.map(\.udid) == [Self.iPhoneUDID])
    }

    // Background polls only ask usbmuxd; devicectl runs when the USB list changes or a device waits for Trust.
    @Test func quickPollSkipsDevicectlUntilSomethingChanges() {
        var devicectlRuns = 0
        var usbSerials = [Self.iPhoneUDID]
        var environment = Self.environment(usbSerials: [])
        environment.usbDeviceSerials = { usbSerials }
        environment.runTool = { _, _ in
            devicectlRuns += 1
            return IOSDeviceToolOutput(status: 0, standardOutput: Self.listing([Self.device(udid: Self.iPhoneUDID, name: "Test iPhone")]),
                                       standardError: "")
        }

        let first = IOSDeviceService.readInventory(environment: environment, previous: nil, includeDetails: false)
        let second = IOSDeviceService.readInventory(environment: environment, previous: first, includeDetails: false)
        #expect(devicectlRuns == 1)
        #expect(second == first)

        usbSerials = [Self.iPhoneUDID, Self.iPadUDID]
        let third = IOSDeviceService.readInventory(environment: environment, previous: second, includeDetails: false)
        #expect(devicectlRuns == 2)
        #expect(third.devices.map(\.isPaired) == [true, false])

        // The iPad hasn't trusted this Mac yet: keep asking, since tapping Trust changes nothing on USB.
        _ = IOSDeviceService.readInventory(environment: environment, previous: third, includeDetails: false)
        #expect(devicectlRuns == 3)
    }

    // A failed listing reports devicectl's own words and keeps the names already known, instead of
    // calling every device untrusted.
    @Test func failedListingKeepsWhatWasKnown() {
        var environment = Self.environment(usbSerials: [Self.iPhoneUDID, Self.iPadUDID])
        let known = IOSDevice(udid: Self.iPhoneUDID, name: "Test iPhone", modelName: nil, isIPad: false, osVersion: "27.2",
                              developerMode: .enabled, isPaired: true)
        environment.runTool = { _, _ in
            IOSDeviceToolOutput(status: 69, standardOutput: Data(), standardError: "You have not agreed to the Xcode license.\nMore")
        }

        let inventory = IOSDeviceService.readInventory(
            environment: environment,
            previous: IOSDeviceInventory(tools: .ready, devices: [known], usbSerials: [Self.iPhoneUDID]),
            includeDetails: true
        )

        #expect(inventory.tools == .devicectlFailed("You have not agreed to the Xcode license."))
        #expect(inventory.devices.map(\.name) == ["Test iPhone", "iPhone or iPad"])
    }

    @Test func nothingOnUSBNeedsNoDevicectl() {
        var devicectlRuns = 0
        var environment = Self.environment(usbSerials: [])
        environment.runTool = { _, _ in
            devicectlRuns += 1
            return IOSDeviceToolOutput(status: 0, standardOutput: Data(), standardError: "")
        }
        let inventory = IOSDeviceService.readInventory(environment: environment)
        #expect(inventory.devices.isEmpty)
        #expect(inventory.tools == .ready)
        #expect(devicectlRuns == 0)
    }

    @Test func xcodeThatNeverOpenedHasNoRVICtl() {
        var environment = Self.environment(usbSerials: [])
        environment.isExecutable = { _ in false }
        #expect(IOSDeviceService.readInventory(environment: environment).tools == .xcodeNotSetUp)
    }

    @Test func startReturnsTheInterfaceOnceItExists() throws {
        var environment = Self.environment(usbSerials: [])
        environment.runTool = { _, arguments in
            #expect(arguments == ["-s", Self.iPhoneUDID])
            return IOSDeviceToolOutput(status: 0, standardOutput: Data("Starting device \(Self.iPhoneUDID) [SUCCEEDED] with interface rvi0".utf8),
                                       standardError: "")
        }
        environment.interfaceExists = { $0 == "rvi0" }

        let result = try Self.start(with: environment)
        #expect(result == .success("rvi0"))
    }

    // rvictl -s makes a new rviN every call: a second start reuses the device's interface instead.
    @Test func secondStartReusesTheDevicesInterface() throws {
        let runs = Counter()
        var environment = Self.environment(usbSerials: [])
        environment.runTool = { _, arguments in
            runs.append(arguments)
            return IOSDeviceToolOutput(status: 0, standardOutput: Data("Starting device X [SUCCEEDED] with interface rvi0".utf8), standardError: "")
        }
        environment.interfaceExists = { $0 == "rvi0" }
        let service = IOSDeviceService(environment: environment, callbackQueue: DispatchQueue(label: "IOSDeviceServiceTests.reuse"))

        #expect(try Self.start(on: service) == .success("rvi0"))
        #expect(try Self.start(on: service) == .success("rvi0"))
        #expect(runs.values.filter { $0.first == "-s" }.count == 1)
    }

    // -x removes one interface per call and always says it succeeded; stop while the count still drops.
    @Test func clearingRemovesEveryInterfaceOfTheDevice() {
        let remaining = Counter()
        remaining.set(3)
        var environment = Self.environment(usbSerials: [])
        environment.remoteInterfaceNames = { Set((0..<remaining.value).map { "rvi\($0)" }) }
        environment.runTool = { _, _ in
            remaining.set(max(0, remaining.value - 1))
            return IOSDeviceToolOutput(status: 0, standardOutput: Data("[SUCCEEDED]".utf8), standardError: "")
        }

        IOSDeviceService.clearInterfaces(udid: Self.iPhoneUDID, environment: environment)
        #expect(remaining.value == 0)
    }

    @Test func startExplainsWhatToDoWhenRVICtlFails() throws {
        var environment = Self.environment(usbSerials: [])
        environment.runTool = { _, _ in IOSDeviceToolOutput(status: 0, standardOutput: Data(), standardError: "") }

        let result = try Self.start(with: environment)
        guard case .failure(let error) = result else {
            Issue.record("Expected a failure")
            return
        }
        #expect(error.message.contains("Unplug it, plug it back in"))
    }

    // MARK: Helpers

    private static func start(with environment: IOSDeviceToolEnvironment) throws -> Result<String, IOSDeviceServiceError> {
        try start(on: IOSDeviceService(environment: environment, callbackQueue: DispatchQueue(label: "IOSDeviceServiceTests")))
    }

    private static func start(on service: IOSDeviceService) throws -> Result<String, IOSDeviceServiceError> {
        let done = DispatchSemaphore(value: 0)
        var result: Result<String, IOSDeviceServiceError>?
        let device = IOSDevice(udid: iPhoneUDID, name: "Test iPhone", modelName: nil, isIPad: false, osVersion: "27.2",
                               developerMode: .enabled, isPaired: true)
        service.startRemoteInterface(for: device) {
            result = $0
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 10) == .success)
        return try #require(result)
    }

    private static func environment(usbSerials: [String]) -> IOSDeviceToolEnvironment {
        IOSDeviceToolEnvironment(
            usbDeviceSerials: { usbSerials },
            devicectlPath: { "/usr/bin/true" },
            runTool: { _, _ in IOSDeviceToolOutput(status: 0, standardOutput: listing([]), standardError: "") },
            isExecutable: { _ in true },
            interfaceExists: { _ in false },
            remoteInterfaceNames: { [] }
        )
    }

    private static func device(
        udid: String,
        name: String,
        deviceType: String = "iPhone",
        platform: String = "iOS",
        reality: String = "physical",
        os: String = "27.2",
        developerMode: String = "enabled",
        pairing: String = "paired"
    ) -> [String: Any] {
        [
            "hardwareProperties": [
                "udid": udid, "platform": platform, "deviceType": deviceType, "reality": reality,
                "marketingName": deviceType == "iPad" ? "iPad Air" : "iPhone 17 Pro Max",
            ],
            "deviceProperties": ["name": name, "osVersionNumber": os, "developerModeStatus": developerMode],
            "connectionProperties": ["pairingState": pairing, "transportType": "localNetwork"],
        ]
    }

    private static func listing(_ devices: [[String: Any]]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["info": ["outcome": "success"], "result": ["devices": devices]])) ?? Data()
    }
}

/// A small thread-safe box for values the service's queue writes and the test reads.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    private var calls: [[String]] = []

    var value: Int { lock.withLock { stored } }
    var values: [[String]] { lock.withLock { calls } }
    func set(_ value: Int) { lock.withLock { stored = value } }
    func append(_ arguments: [String]) { lock.withLock { calls.append(arguments) } }
}
