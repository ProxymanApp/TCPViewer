//
//  AndroidCaptureViewModelTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import TCPViewer

/// The Android guide: what it shows for each device, and the tcpdump stream's life alongside the live capture.
struct AndroidCaptureViewModelTests {
    private static let emulator = AndroidDevice(serial: "emulator-5554", connectionState: .ready, isUSB: false,
                                                name: "Pixel 10 Pro 2", model: nil, osVersion: "16", rootAccess: .su)
    private static let phone = IOSDevice(udid: "UDID-1", name: "Test iPhone", modelName: "iPhone 17", isIPad: false,
                                         osVersion: "27.2", developerMode: .enabled, isPaired: true)

    @Test func missingADBComesFirstThenWaitingThenReady() {
        let model = makeModel()
        #expect(model.stage == .loading)
        model.apply(AndroidDeviceInventory(tools: .adbMissing, devices: []))
        #expect(model.stage == .adbMissing)
        model.apply(AndroidDeviceInventory(tools: .serverNotRunning, devices: []))
        #expect(model.stage == .waiting)
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        #expect(model.stage == .ready(Self.emulator))
    }

    @Test func deviceWithoutRootExplainsIt() {
        var stock = Self.emulator
        stock.rootAccess = .none
        let model = makeModel()
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [stock]))
        #expect(model.stage == .issue(stock, .needsRoot))
    }

    @Test func startHandsTheStreamToTheAppAndShowsCapturingOnceListed() throws {
        let service = FakeAndroidService()
        let delegate = RecordingAndroidDelegate()
        let model = makeModel(service: service)
        model.delegate = delegate
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))

        model.startCapture()
        #expect(model.stage == .starting(Self.emulator))
        let process = service.complete()
        #expect(delegate.preparedInterfaceIDs == ["adb:emulator-5554"])

        model.captureDidStart(serial: "emulator-5554")
        // A snapshot from before the attach doesn't list the stream yet: it keeps running.
        model.updateLiveCapture(capturingInterfaceIDs: ["en0"], isCapturing: true)
        #expect(process.stopCount == 0)
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "adb:emulator-5554"], isCapturing: true)
        #expect(model.stage == .capturing(Self.emulator, interfaceID: "adb:emulator-5554"))

        model.stopCapture()
        #expect(delegate.stoppedInterfaceIDs == ["adb:emulator-5554"])
        #expect(process.stopCount == 1)
        #expect(model.stage == .ready(Self.emulator))
    }

    // Stopping the whole capture (or the core dropping the stream) stops the device's tcpdump too.
    @Test func leavingTheLiveCaptureStopsTCPDump() {
        let service = FakeAndroidService()
        let model = makeModel(service: service)
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        model.startCapture()
        let process = service.complete()
        model.captureDidStart(serial: "emulator-5554")
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "adb:emulator-5554"], isCapturing: true)

        model.updateLiveCapture(capturingInterfaceIDs: ["en0"], isCapturing: false)
        #expect(process.stopCount == 1)
        #expect(model.stage == .ready(Self.emulator))
    }

    @Test func streamEndingShowsWhy() {
        let service = FakeAndroidService()
        let model = makeModel(service: service)
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        model.startCapture()
        _ = service.complete()
        model.captureDidStart(serial: "emulator-5554")

        service.end("tcpdump: any: You don't have permission to capture on that device")
        #expect(model.stage == .failed(Self.emulator, message: "tcpdump: any: You don't have permission to capture on that device"))
    }

    @Test func failedStartShowsTheServicesReason() {
        let service = FakeAndroidService()
        let model = makeModel(service: service)
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        model.startCapture()
        service.fail("Pixel 10 Pro 2 has no tcpdump, which TCP Viewer needs to capture its traffic.")
        #expect(model.stage == .failed(Self.emulator, message: "Pixel 10 Pro 2 has no tcpdump, which TCP Viewer needs to capture its traffic."))
    }

    // A failure reported for another device never stops this one's running capture.
    @Test func aResultForAnotherDeviceLeavesThisCaptureAlone() {
        let service = FakeAndroidService()
        let model = makeModel(service: service)
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        model.startCapture()
        let process = service.complete()
        model.captureDidStart(serial: "emulator-5554")
        model.updateLiveCapture(capturingInterfaceIDs: ["en0", "adb:emulator-5554"], isCapturing: true)

        model.captureDidFail(serial: "R58M123ABC", message: "Start a capture before adding adb:R58M123ABC.")
        model.captureDidStart(serial: "R58M123ABC")
        #expect(process.stopCount == 0)
        #expect(model.stage == .capturing(Self.emulator, interfaceID: "adb:emulator-5554"))
    }

    // An iPhone's and an Android device's starts can overlap: each result reaches its own guide.
    @MainActor @Test func overlappingStartsReachTheirOwnGuides() {
        let center = NotificationCenter()
        let iPhoneService = FakeIOSService()
        let iPhoneModel = DeviceCaptureViewModel(monitor: IOSDeviceMonitor(service: iPhoneService, notificationCenter: center),
                                                 service: iPhoneService, notificationCenter: center)
        let androidService = FakeAndroidService()
        let androidModel = AndroidCaptureViewModel(monitor: AndroidDeviceMonitor(service: androidService, notificationCenter: center),
                                                   service: androidService, notificationCenter: center)
        let controller = DeviceCaptureViewController(viewModel: iPhoneModel, androidViewModel: androidModel)
        iPhoneModel.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        androidModel.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))

        iPhoneModel.startCapture()
        androidModel.startCapture()
        let process = androidService.complete()
        #expect(iPhoneModel.stage == .starting(Self.phone))

        controller.captureDidStart(for: PacketSourceDevice(Self.phone))
        #expect(iPhoneModel.stage == .ready(Self.phone))
        #expect(androidModel.stage == .starting(Self.emulator))

        controller.captureDidFail(for: PacketSourceDevice(Self.emulator), message: "This Mac's capture didn't start.")
        #expect(androidModel.stage == .failed(Self.emulator, message: "This Mac's capture didn't start."))
        #expect(iPhoneModel.stage == .ready(Self.phone))
        #expect(process.stopCount == 1)
    }

    // The sidebar's Start Capture can reach a device without root: the guide keeps explaining it instead.
    @Test func startWaitsForADeviceThatIsntReady() {
        var stock = Self.emulator
        stock.rootAccess = .none
        let model = makeModel()
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [stock]))

        model.startCapture()
        #expect(model.stage == .issue(stock, .needsRoot))
    }

    // A device row's menu starts and stops the device it names, whichever guide is on screen.
    @MainActor @Test func sidebarMenuStartsAndStopsTheDeviceItNames() {
        let center = NotificationCenter()
        let iPhoneService = FakeIOSService()
        let iPhoneModel = DeviceCaptureViewModel(monitor: IOSDeviceMonitor(service: iPhoneService, notificationCenter: center),
                                                 service: iPhoneService, notificationCenter: center)
        let androidService = FakeAndroidService()
        let androidModel = AndroidCaptureViewModel(monitor: AndroidDeviceMonitor(service: androidService, notificationCenter: center),
                                                   service: androidService, notificationCenter: center)
        let controller = DeviceCaptureViewController(viewModel: iPhoneModel, androidViewModel: androidModel)
        iPhoneModel.apply(IOSDeviceInventory(tools: .ready, devices: [Self.phone]))
        androidModel.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))

        // A device unplugged before the click starts nothing, not the first device that's left.
        controller.startCapture(deviceID: "R58M-UNPLUGGED")
        #expect(iPhoneModel.stage == .ready(Self.phone))
        #expect(androidModel.stage == .ready(Self.emulator))

        controller.startCapture(deviceID: Self.emulator.serial)
        #expect(androidModel.stage == .starting(Self.emulator))
        #expect(iPhoneModel.stage == .ready(Self.phone))

        let process = androidService.complete()
        controller.captureDidStart(for: PacketSourceDevice(Self.emulator))
        androidModel.updateLiveCapture(capturingInterfaceIDs: ["en0", "adb:emulator-5554"], isCapturing: true)
        #expect(controller.isCapturing(deviceID: Self.emulator.serial))
        #expect(!controller.isCapturing(deviceID: Self.phone.udid))

        // The guide moved on to the iPhone; stopping the Android row still stops the Android device.
        controller.selectDevice(id: Self.phone.udid)
        controller.stopCapture(deviceID: Self.emulator.serial)
        #expect(process.stopCount == 1)
        #expect(!controller.isCapturing(deviceID: Self.emulator.serial))
        #expect(androidModel.stage == .ready(Self.emulator))
    }

    @Test func sidebarSerialsAreRecognised() {
        let model = makeModel()
        model.apply(AndroidDeviceInventory(tools: .ready, devices: [Self.emulator]))
        #expect(model.knowsDevice(serial: "emulator-5554"))
        #expect(!model.knowsDevice(serial: "00008150-0001"))
    }

    private func makeModel(service: FakeAndroidService = FakeAndroidService()) -> AndroidCaptureViewModel {
        let center = NotificationCenter()
        return AndroidCaptureViewModel(monitor: AndroidDeviceMonitor(service: service, notificationCenter: center),
                                       service: service, notificationCenter: center)
    }
}

private final class FakeAndroidService: AndroidDeviceServicing {
    private var pending: ((Result<AndroidCaptureProcess, AndroidDeviceServiceError>) -> Void)?
    private var onEnd: ((String) -> Void)?

    func refresh(startsServer: Bool, completion: @escaping (AndroidDeviceInventory) -> Void) {}

    func startCapture(for device: AndroidDevice, onEnd: @escaping (String) -> Void,
                      completion: @escaping (Result<AndroidCaptureProcess, AndroidDeviceServiceError>) -> Void) {
        pending = completion
        self.onEnd = onEnd
    }

    func complete() -> StopCounter {
        let counter = StopCounter()
        pending?(.success(AndroidCaptureProcess(output: Pipe().fileHandleForReading, stop: { counter.stopCount += 1 })))
        return counter
    }

    func fail(_ message: String) {
        pending?(.failure(AndroidDeviceServiceError(message: message)))
    }

    func end(_ message: String) {
        onEnd?(message)
    }
}

/// Hands out rvi0 at once, so the iPhone's start waits only for the app's result.
private final class FakeIOSService: IOSDeviceServicing {
    func refresh(previous: IOSDeviceInventory?, includeDetails: Bool, completion: @escaping (IOSDeviceInventory) -> Void) {}

    func startRemoteInterface(for device: IOSDevice, completion: @escaping (Result<String, IOSDeviceServiceError>) -> Void) {
        completion(.success("rvi0"))
    }

    func stopRemoteInterface(udid: String) {}
}

private final class StopCounter {
    var stopCount = 0
}

private final class RecordingAndroidDelegate: AndroidCaptureViewModelDelegate {
    var preparedInterfaceIDs: [String] = []
    var stoppedInterfaceIDs: [String] = []

    func androidCaptureViewModelDidChange(_ viewModel: AndroidCaptureViewModel) {}

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didPrepareStream stream: FileHandle,
                                 interfaceID: String, for device: AndroidDevice) {
        preparedInterfaceIDs.append(interfaceID)
    }

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestStopCaptureOn interfaceID: String) {
        stoppedInterfaceIDs.append(interfaceID)
    }

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestPacketsFor device: AndroidDevice) {}
}
