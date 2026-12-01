//
//  DeviceCaptureViewModelTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import TCPViewer

struct DeviceCaptureViewModelTests {
    private static let phone = IOSDevice(udid: "UDID-1", name: "Test iPhone", modelName: "iPhone 17", isIPad: false,
                                         osVersion: "27.2", developerMode: .enabled, isPaired: true)

    @Test func noDeviceWaitsAndMissingXcodeComesFirst() {
        let model = makeModel()
        #expect(model.stage == .loading)

        model.apply(IOSDeviceInventory(tools: .ready, devices: []))
        #expect(model.stage == .waiting)

        model.apply(IOSDeviceInventory(tools: .xcodeMissing, devices: [Self.phone]))
        #expect(model.stage == .toolsMissing(.xcodeMissing))
    }

    @Test func oldIOSIsNotSupported() {
        var old = Self.phone
        old.osVersion = "26.3"
        let model = makeModel()
        model.apply(IOSDeviceInventory(tools: .ready, devices: [old]))
        #expect(model.stage == .issue(old, .osTooOld(version: "26.3")))
    }

    // Turning on Developer Mode restarts the device: the guide waits for it, then shows the last step, then Ready.
    @Test func developerModeWalkthroughFollowsTheRestart() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let model = makeModel(now: { clock })
        var off = Self.phone
        off.developerMode = .disabled

        model.apply(IOSDeviceInventory(tools: .ready, devices: [off]))
        #expect(model.stage == .developerMode(off, afterRestart: false))

        model.apply(IOSDeviceInventory(tools: .ready, devices: []))
        #expect(model.stage == .restarting(off))

        clock += 30
        model.apply(IOSDeviceInventory(tools: .ready, devices: [off]))
        #expect(model.stage == .developerMode(off, afterRestart: true))

        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        #expect(model.stage == .ready(Self.phone))
    }

    @Test func restartingGivesUpAfterFiveMinutes() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let model = makeModel(now: { clock })
        var off = Self.phone
        off.developerMode = .disabled
        model.apply(IOSDeviceInventory(tools: .ready, devices: [off]))
        model.apply(IOSDeviceInventory(tools: .ready, devices: []))

        clock += DeviceCaptureViewModel.restartPatience + 1
        model.apply(IOSDeviceInventory(tools: .ready, devices: []))
        #expect(model.stage == .waiting)
    }

    @Test func startCaptureHandsTheInterfaceToTheAppAndShowsCapturing() {
        let service = FakeDeviceService()
        service.startResult = .success("rvi0")
        let delegate = RecordingDelegate()
        let model = makeModel(service: service)
        model.delegate = delegate
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))

        model.startCapture()
        #expect(delegate.preparedInterfaces == ["rvi0"])
        #expect(model.stage == .starting(Self.phone))

        // The device joined a capture that also reads this Mac's Wi-Fi, reported by its capture identifier.
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "rvi@UDID-1"], isCapturing: true)
        model.captureDidStart()
        #expect(model.stage == .capturing(Self.phone, interfaceName: "rvi0"))

        // A capture of this Mac alone isn't this device's capture.
        model.updateLiveCapture(capturingInterfaceIDs: ["en0"], isCapturing: true)
        #expect(model.stage == .ready(Self.phone))
    }

    @Test func failedStartShowsWhyAndClearsWhenTheDeviceLeaves() {
        let service = FakeDeviceService()
        service.startResult = .failure(IOSDeviceServiceError(message: "Unplug it and try again."))
        let model = makeModel(service: service)
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))

        model.startCapture()
        #expect(model.stage == .failed(Self.phone, message: "Unplug it and try again."))

        model.apply(IOSDeviceInventory(tools: .ready, devices: []))
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        #expect(model.stage == .ready(Self.phone))
    }

    @Test func stopCaptureDetachesOnlyThisDevice() {
        let service = FakeDeviceService()
        service.startResult = .success("rvi0")
        let delegate = RecordingDelegate()
        let model = makeModel(service: service)
        model.delegate = delegate
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        model.startCapture()
        model.captureDidStart()
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "rvi@UDID-1"], isCapturing: true)

        model.showPackets()
        model.stopCapture()

        #expect(delegate.packetRequests == [Self.phone.udid])
        #expect(delegate.stopRequests == ["rvi0"])
        #expect(service.stoppedUDIDs == [Self.phone.udid])
        #expect(model.stage == .ready(Self.phone))
    }

    // The sidebar's Start Capture can reach a device the guide can't start yet: it keeps showing the fix instead.
    @Test func startWaitsForADeviceThatIsntReady() {
        var untrusted = Self.phone
        untrusted.isPaired = false
        let delegate = RecordingDelegate()
        let model = makeModel()
        model.delegate = delegate
        model.apply(IOSDeviceInventory(tools: .ready, devices: [untrusted]))

        model.startCapture()
        #expect(model.stage == .issue(untrusted, .notTrusted))
        #expect(delegate.preparedInterfaces.isEmpty)
    }

    // The sidebar asks about each device's row, not only the one the guide shows.
    @Test func capturingIsKnownForADeviceTheGuideDoesntShow() {
        let service = FakeDeviceService()
        service.startResult = .success("rvi0")
        let tablet = IOSDevice(udid: "UDID-2", name: "Test iPad", modelName: nil, isIPad: true, osVersion: "27.2",
                               developerMode: .enabled, isPaired: true)
        let model = makeModel(service: service)
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone, tablet]))
        model.startCapture()
        model.captureDidStart()
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "rvi@UDID-1"], isCapturing: true)

        model.selectDevice(udid: tablet.udid)
        #expect(model.isCapturing(udid: Self.phone.udid))
        #expect(!model.isCapturing(udid: tablet.udid))

        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "rvi@UDID-1"], isCapturing: false)
        #expect(!model.isCapturing(udid: Self.phone.udid))
    }

    @Test func choosingAnotherDeviceSwitchesTheGuide() {
        let tablet = IOSDevice(udid: "UDID-2", name: "Test iPad", modelName: nil, isIPad: true, osVersion: "25.0",
                               developerMode: .enabled, isPaired: true)
        let model = makeModel()
        model.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone, tablet]))
        #expect(model.stage == .ready(Self.phone))

        model.selectDevice(udid: tablet.udid)
        #expect(model.stage == .issue(tablet, .osTooOld(version: "25.0")))
    }

    // devicectl failing says nothing about trust: the guide shows the tool problem instead of Trust This Mac.
    @Test func failingDevicectlIsItsOwnStage() {
        let model = makeModel()
        model.apply(IOSDeviceInventory(tools: .devicectlFailed("license not accepted"), devices: [Self.phone]))
        #expect(model.stage == .toolsMissing(.devicectlFailed("license not accepted")))
    }

    @Test func monitorUpdatesReachThePage() {
        let service = FakeDeviceService()
        service.inventory = IOSDeviceInventory(tools: .ready, devices: [Self.phone], usbSerials: [Self.phone.udid])
        let center = NotificationCenter()
        let monitor = IOSDeviceMonitor(service: service, notificationCenter: center)
        let model = DeviceCaptureViewModel(monitor: monitor, service: service, notificationCenter: center)
        #expect(model.stage == .loading)

        // The page asks for details as it appears; the monitor's answer reaches it through the notification.
        model.setActive(true)
        #expect(model.stage == .ready(Self.phone))
        #expect(service.detailedRefreshes == 1)
    }

    private func makeModel(service: FakeDeviceService = FakeDeviceService(), now: @escaping () -> Date = Date.init) -> DeviceCaptureViewModel {
        let center = NotificationCenter()
        return DeviceCaptureViewModel(monitor: IOSDeviceMonitor(service: service, notificationCenter: center), service: service,
                                      notificationCenter: center, now: now)
    }
}

/// Answers synchronously, so the tests read the stage right after each call.
private final class FakeDeviceService: IOSDeviceServicing {
    var inventory = IOSDeviceInventory.empty
    var startResult: Result<String, IOSDeviceServiceError> = .failure(IOSDeviceServiceError(message: "not set"))
    private(set) var stoppedUDIDs: [String] = []
    private(set) var detailedRefreshes = 0

    func refresh(previous: IOSDeviceInventory?, includeDetails: Bool, completion: @escaping (IOSDeviceInventory) -> Void) {
        if includeDetails { detailedRefreshes += 1 }
        completion(inventory)
    }

    func startRemoteInterface(for device: IOSDevice, completion: @escaping (Result<String, IOSDeviceServiceError>) -> Void) {
        completion(startResult)
    }

    func stopRemoteInterface(udid: String) {
        stoppedUDIDs.append(udid)
    }
}

private final class RecordingDelegate: DeviceCaptureViewModelDelegate {
    private(set) var preparedInterfaces: [String] = []
    private(set) var stopRequests: [String] = []
    private(set) var packetRequests: [String] = []

    func deviceCaptureViewModelDidChange(_ viewModel: DeviceCaptureViewModel) {}

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didPrepareInterface interfaceName: String, for device: IOSDevice) {
        preparedInterfaces.append(interfaceName)
    }

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestStopCaptureOn interfaceName: String) {
        stopRequests.append(interfaceName)
    }

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestPacketsFor device: IOSDevice) {
        packetRequests.append(device.udid)
    }
}
