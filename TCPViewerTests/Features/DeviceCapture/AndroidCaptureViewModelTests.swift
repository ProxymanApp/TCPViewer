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

        model.captureDidStart()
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
        model.captureDidStart()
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
        model.captureDidStart()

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
