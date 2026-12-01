//
//  AndroidCaptureViewModel.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

protocol AndroidCaptureViewModelDelegate: AnyObject {
    func androidCaptureViewModelDidChange(_ viewModel: AndroidCaptureViewModel)
    /// The device's tcpdump is streaming: add `stream` to the live capture as `interfaceID`.
    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didPrepareStream stream: FileHandle,
                                 interfaceID: String, for device: AndroidDevice)
    /// Stop capturing the device on `interfaceID`; the rest of the capture carries on.
    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestStopCaptureOn interfaceID: String)
    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestPacketsFor device: AndroidDevice)
}

/// Drives the Device page's Android guide: follows the shared adb monitor, and starts or stops a device's
/// tcpdump stream. The stream stops whenever the live capture no longer reads it.
final class AndroidCaptureViewModel {
    private struct LiveCapture: Equatable {
        var interfaceIDs: Set<String> = []
        var isCapturing = false
    }

    weak var delegate: AndroidCaptureViewModelDelegate?
    private(set) var stage: AndroidCaptureStage = .loading
    private(set) var devices: [AndroidDevice] = []
    private(set) var selectedSerial: String?

    private let monitor: AndroidDeviceMonitor
    private let service: AndroidDeviceServicing
    private let notificationCenter: NotificationCenter
    private var observer: NSObjectProtocol?
    private var inventory: AndroidDeviceInventory?
    private var startingSerial: String?
    private var failure: (serial: String, message: String)?
    /// Each device's running tcpdump, by serial.
    private var captures: [String: AndroidCaptureProcess] = [:]
    /// Devices whose stream the live capture took, and whether a snapshot has listed it yet. Once listed,
    /// leaving the capture stops the device's tcpdump; a snapshot from before the attach can't.
    private var attachedSerials: [String: Bool] = [:]
    private var liveCapture = LiveCapture()
    private var isActive = false

    init(
        monitor: AndroidDeviceMonitor = .shared,
        service: AndroidDeviceServicing = AndroidDeviceService.shared,
        notificationCenter: NotificationCenter = .default
    ) {
        self.monitor = monitor
        self.service = service
        self.notificationCenter = notificationCenter
        observer = notificationCenter.addObserver(forName: AndroidDeviceMonitor.didChangeNotification, object: monitor, queue: .main) { [weak self] _ in
            guard let self, let inventory = self.monitor.inventory else { return }
            self.apply(inventory)
        }
        if let inventory = monitor.inventory { apply(inventory) }
    }

    deinit {
        if let observer { notificationCenter.removeObserver(observer) }
        if isActive { monitor.setPageVisible(false) }
        captures.values.forEach { $0.stop() }
    }

    // While the Android guide is on screen, the monitor keeps adb's server running.
    func setActive(_ isActive: Bool) {
        guard isActive != self.isActive else { return }
        self.isActive = isActive
        monitor.setPageVisible(isActive)
    }

    func refresh() {
        monitor.refresh()
    }

    func apply(_ inventory: AndroidDeviceInventory) {
        self.inventory = inventory
        devices = inventory.devices
        if let failure, !devices.contains(where: { $0.serial == failure.serial }) { self.failure = nil }
        recomputeStage()
    }

    /// Mirrors the app's live capture; a device whose stream it dropped (stopped, unplugged) stops its tcpdump.
    func updateLiveCapture(capturingInterfaceIDs: Set<String>, isCapturing: Bool) {
        let capture = LiveCapture(interfaceIDs: capturingInterfaceIDs, isCapturing: isCapturing)
        guard capture != liveCapture else { return }
        liveCapture = capture
        for (serial, wasListed) in attachedSerials {
            let isListed = isCapturing && capturingInterfaceIDs.contains(AndroidDevice.interfaceID(serial: serial))
            if isListed {
                attachedSerials[serial] = true
            } else if wasListed {
                attachedSerials[serial] = nil
                captures.removeValue(forKey: serial)?.stop()
            }
        }
        recomputeStage()
    }

    /// Whether adb lists this serial: the sidebar's device rows mix iPhones and Android devices.
    func knowsDevice(serial: String) -> Bool {
        devices.contains { $0.serial == serial }
    }

    /// Whether the live capture took this page's stream for the device and still reads it, shown or not.
    func isCapturing(serial: String) -> Bool {
        attachedSerials[serial] != nil && liveCapture.isCapturing &&
            liveCapture.interfaceIDs.contains(AndroidDevice.interfaceID(serial: serial))
    }

    /// Shows this device's guide, e.g. after its row in the sidebar was clicked.
    func selectDevice(serial: String) {
        guard serial != selectedSerial else { return }
        selectedSerial = serial
        recomputeStage()
    }

    // Starts the shown device; a device that isn't ready keeps its guide step (e.g. Allow USB debugging).
    func startCapture() {
        guard stage.canStartCapture, let device = stage.device, startingSerial == nil else { return }
        startingSerial = device.serial
        failure = nil
        recomputeStage()
        service.startCapture(for: device, onEnd: { [weak self] message in
            self?.captureDidEnd(serial: device.serial, message: message)
        }, completion: { [weak self] result in
            guard let self else {
                if case .success(let process) = result { process.stop() }
                return
            }
            switch result {
            case .success(let process):
                self.captures[device.serial] = process
                self.delegate?.androidCaptureViewModel(self, didPrepareStream: process.output, interfaceID: device.interfaceID, for: device)
            case .failure(let error):
                self.captureDidFail(serial: device.serial, message: error.message)
            }
        })
    }

    /// The app added this device's stream to the live capture. A stream that already ended (its tcpdump failed)
    /// isn't starting any more, so it isn't marked attached.
    func captureDidStart(serial: String) {
        guard startingSerial == serial else { return }
        if captures[serial] != nil {
            attachedSerials[serial] = liveCapture.isCapturing && liveCapture.interfaceIDs.contains(AndroidDevice.interfaceID(serial: serial))
        }
        startingSerial = nil
        recomputeStage()
    }

    /// Starting this device failed, here or while the app added its stream; only its own tcpdump stops.
    func captureDidFail(serial: String, message: String) {
        failure = (serial, message)
        attachedSerials[serial] = nil
        captures.removeValue(forKey: serial)?.stop()
        if startingSerial == serial { startingSerial = nil }
        recomputeStage()
    }

    func stopCapture() {
        guard case .capturing(let device, let interfaceID) = stage else { return }
        delegate?.androidCaptureViewModel(self, didRequestStopCaptureOn: interfaceID)
        attachedSerials[device.serial] = nil
        captures.removeValue(forKey: device.serial)?.stop()
        recomputeStage()
    }

    func showPackets() {
        guard case .capturing(let device, _) = stage else { return }
        delegate?.androidCaptureViewModel(self, didRequestPacketsFor: device)
    }

    // The stream ended by itself: adb lost the device, or tcpdump stopped.
    private func captureDidEnd(serial: String, message: String) {
        guard captures.removeValue(forKey: serial) != nil else { return }
        attachedSerials[serial] = nil
        if startingSerial == serial { startingSerial = nil }
        failure = (serial, message)
        recomputeStage()
    }

    // MARK: Stage

    private func selectedDevice() -> AndroidDevice? {
        devices.first { $0.serial == selectedSerial } ?? devices.first
    }

    private func recomputeStage() {
        let previous = stage
        stage = makeStage()
        selectedSerial = stage.device?.serial ?? selectedSerial
        if stage != previous { delegate?.androidCaptureViewModelDidChange(self) }
    }

    private func makeStage() -> AndroidCaptureStage {
        guard let inventory else { return .loading }
        if inventory.tools == .adbMissing { return .adbMissing }
        guard let device = selectedDevice() else { return .waiting }
        if isCapturing(serial: device.serial) {
            return .capturing(device, interfaceID: device.interfaceID)
        }
        if startingSerial == device.serial { return .starting(device) }
        if let failure, failure.serial == device.serial { return .failed(device, message: failure.message) }
        if let issue = AndroidDeviceIssue.issue(for: device) { return .issue(device, issue) }
        return .ready(device)
    }
}
