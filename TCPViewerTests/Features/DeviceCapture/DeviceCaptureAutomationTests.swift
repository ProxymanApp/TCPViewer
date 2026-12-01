//
//  DeviceCaptureAutomationTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation
import Testing
@testable import TCPViewer

/// MCP and tcpviewer-cli see connected devices through fresh monitor reads, one status per device, and the
/// guide's stages as start/stop progress.
struct DeviceCaptureAutomationTests {
    private static let phone = IOSDevice(udid: "UDID-1", name: "Test iPhone", modelName: "iPhone 17", isIPad: false,
                                         osVersion: "27.2", developerMode: .enabled, isPaired: true)
    private static let emulator = AndroidDevice(serial: "emulator-5554", connectionState: .ready, isUSB: false,
                                                name: "Pixel 10 Pro 2", model: nil, osVersion: "16", rootAccess: .su)

    // MARK: Device list

    @Test func readyDevicesListEveryFieldAutomationNeeds() throws {
        let data = TCPViewerMCPDeviceCapture.data(TCPViewerMCPDeviceList(
            iOS: IOSDeviceInventory(tools: .ready, devices: [Self.phone]),
            android: AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]),
            capturingDeviceIDs: ["emulator-5554"]
        ))

        #expect(data["count"] == .int(2))
        let devices = try #require(data["devices"]?.arrayValue?.compactMap { $0.objectValue })
        #expect(devices.map { $0["id"] } == [.string("UDID-1"), .string("emulator-5554")])
        #expect(devices[0]["kind"] == .string("iphone"))
        #expect(devices[0]["platform"] == .string("iOS"))
        #expect(devices[0]["model"] == .string("iPhone 17"))
        #expect(devices[0]["connection"] == .string("usb"))
        #expect(devices[0]["status"] == .string("ready"))
        #expect(devices[0]["message"] == nil)
        #expect(devices[0]["capturing"] == .bool(false))
        #expect(devices[0]["capture_interface_id"] == .string("rvi@UDID-1"))
        #expect(devices[1]["kind"] == .string("android"))
        #expect(devices[1]["connection"] == .string("emulator"))
        #expect(devices[1]["model"] == .null)
        #expect(devices[1]["capturing"] == .bool(true))
        #expect(devices[1]["capture_interface_id"] == .string("adb:emulator-5554"))
        #expect(data["apple_tools"]?.objectValue?["status"] == .string("ready"))
        #expect(data["android_tools"]?.objectValue?["status"] == .string("ready"))
    }

    // A device that can't be captured yet says why, in the guide's words, so the agent can tell the user.
    @Test func blockedDevicesExplainWhatTheUserMustDo() throws {
        var untrusted = Self.phone
        untrusted.isPaired = false
        var stock = Self.emulator
        stock.rootAccess = .none
        let wireless = AndroidDevice(serial: "192.168.1.20:5555", connectionState: .ready, isUSB: false,
                                     name: "Pixel 9", model: "Pixel 9", osVersion: "16", rootAccess: .su)
        let data = TCPViewerMCPDeviceCapture.data(TCPViewerMCPDeviceList(
            iOS: IOSDeviceInventory(tools: .ready, devices: [untrusted]),
            android: AndroidDeviceInventory(tools: .ready, devices: [stock, wireless])
        ))

        let devices = try #require(data["devices"]?.arrayValue?.compactMap { $0.objectValue })
        #expect(devices.map { $0["status"] } == [.string("not_trusted"), .string("needs_root"), .string("wifi_debugging")])
        #expect(devices[0]["message"]?.stringValue?.contains("tap Trust") == true)
        #expect(devices[1]["message"]?.stringValue?.contains("Google APIs") == true)
        #expect(devices[2]["connection"] == .string("wifi"))
    }

    // Missing tools block every device of that platform, and the tool status says how to fix it.
    @Test func missingToolsOverrideEachDevicesStatus() throws {
        let data = TCPViewerMCPDeviceCapture.data(TCPViewerMCPDeviceList(
            iOS: IOSDeviceInventory(tools: .xcodeMissing, devices: [Self.phone]),
            android: nil
        ))

        let device = try #require(data["devices"]?.arrayValue?.first?.objectValue)
        #expect(device["status"] == .string("xcode_missing"))
        #expect(device["message"] == .string("Install Xcode to capture iPhones and iPads."))
        #expect(data["apple_tools"]?.objectValue?["status"] == .string("xcode_missing"))
        #expect(data["android_tools"]?.objectValue?["status"] == .string("unknown"))
    }

    // MARK: Start and stop progress

    @Test func guideStagesReadAsCaptureProgress() {
        var untrusted = Self.phone
        untrusted.isPaired = false
        #expect(DeviceCaptureStage.ready(Self.phone).captureProgress == .idle)
        #expect(DeviceCaptureStage.starting(Self.phone).captureProgress == .starting)
        #expect(DeviceCaptureStage.capturing(Self.phone, interfaceName: "rvi0").captureProgress == .capturing)
        #expect(DeviceCaptureStage.failed(Self.phone, message: "rvictl failed").captureProgress == .failed("rvictl failed"))
        #expect(DeviceCaptureStage.issue(untrusted, .notTrusted).captureProgress ==
            .blocked(IOSDeviceIssue.notTrusted.message(for: untrusted)))
        #expect(DeviceCaptureStage.developerMode(Self.phone, afterRestart: true).captureProgress ==
            .blocked(IOSDeviceIssue.developerModeOff.message(for: Self.phone)))
        #expect(DeviceCaptureStage.toolsMissing(.xcodeNotSetUp).captureProgress ==
            .blocked("Open Xcode once so it installs its device support."))

        #expect(AndroidCaptureStage.ready(Self.emulator).captureProgress == .idle)
        #expect(AndroidCaptureStage.starting(Self.emulator).captureProgress == .starting)
        #expect(AndroidCaptureStage.capturing(Self.emulator, interfaceID: "adb:emulator-5554").captureProgress == .capturing)
        #expect(AndroidCaptureStage.issue(Self.emulator, .unauthorized).captureProgress ==
            .blocked(AndroidDeviceIssue.unauthorized.message(for: Self.emulator)))
        #expect(AndroidCaptureStage.waiting.captureProgress == .blocked("No Android device is connected."))
    }

    // MARK: Fresh reads

    @Test func iPhoneRefreshCompletesAfterAFullRead() {
        let service = CountingIOSService()
        let monitor = IOSDeviceMonitor(service: service, notificationCenter: NotificationCenter())
        var completions = 0

        monitor.refresh { completions += 1 }
        #expect(completions == 0)
        service.finish(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))

        #expect(completions == 1)
        #expect(service.detailedReads == 1)
        #expect(monitor.inventory?.devices == [Self.phone])
    }

    // A refresh asked during another read waits for the read after it, which reflects the request.
    @Test func refreshDuringAReadWaitsForTheNextOne() {
        let service = CountingIOSService()
        let monitor = IOSDeviceMonitor(service: service, notificationCenter: NotificationCenter())
        var completions = 0

        monitor.refresh()
        monitor.refresh { completions += 1 }
        service.finish(IOSDeviceInventory.empty)
        #expect(completions == 0)
        service.finish(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))

        #expect(completions == 1)
        #expect(monitor.inventory?.devices == [Self.phone])
    }

    // Automation starts adb's server for its read only; background polls never launch it.
    @Test func androidRefreshStartsADBsServerOnlyWhenAsked() {
        let service = RecordingAndroidService()
        let monitor = AndroidDeviceMonitor(service: service, notificationCenter: NotificationCenter())
        var completions = 0

        monitor.refresh(startingServer: true) { completions += 1 }
        service.finish(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        monitor.refresh()
        service.finish(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))

        #expect(service.startsServer == [true, false])
        #expect(completions == 1)
        #expect(monitor.inventory?.devices == [Self.emulator])
    }

    // list_devices answers from both monitors after their fresh reads.
    @Test func automationReadsBothListsBeforeAnswering() {
        let iOSService = CountingIOSService()
        let androidService = RecordingAndroidService()
        let center = NotificationCenter()
        var answered: (IOSDeviceInventory?, AndroidDeviceInventory?)?

        TCPViewerMCPDeviceCapture.refreshInventories(
            iOSMonitor: IOSDeviceMonitor(service: iOSService, notificationCenter: center),
            androidMonitor: AndroidDeviceMonitor(service: androidService, notificationCenter: center)
        ) { answered = ($0, $1) }
        iOSService.finish(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        #expect(answered == nil)
        androidService.finish(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))

        #expect(answered?.0?.devices == [Self.phone])
        #expect(answered?.1?.devices == [Self.emulator])
        #expect(androidService.startsServer == [true])
    }
}

/// Holds each read until the test finishes it, so ordering is explicit.
private final class CountingIOSService: IOSDeviceServicing {
    private var pending: [(IOSDeviceInventory) -> Void] = []
    private(set) var detailedReads = 0

    func refresh(previous: IOSDeviceInventory?, includeDetails: Bool, completion: @escaping (IOSDeviceInventory) -> Void) {
        if includeDetails { detailedReads += 1 }
        pending.append(completion)
    }

    func finish(_ inventory: IOSDeviceInventory) {
        guard !pending.isEmpty else { return }
        pending.removeFirst()(inventory)
    }

    func startRemoteInterface(for device: IOSDevice, completion: @escaping (Result<String, IOSDeviceServiceError>) -> Void) {}
    func stopRemoteInterface(udid: String) {}
}

private final class RecordingAndroidService: AndroidDeviceServicing {
    private var pending: [(AndroidDeviceInventory) -> Void] = []
    private(set) var startsServer: [Bool] = []

    func refresh(startsServer: Bool, completion: @escaping (AndroidDeviceInventory) -> Void) {
        self.startsServer.append(startsServer)
        pending.append(completion)
    }

    func finish(_ inventory: AndroidDeviceInventory) {
        guard !pending.isEmpty else { return }
        pending.removeFirst()(inventory)
    }

    func startCapture(for device: AndroidDevice, onEnd: @escaping (String) -> Void,
                      completion: @escaping (Result<AndroidCaptureProcess, AndroidDeviceServiceError>) -> Void) {}
}
