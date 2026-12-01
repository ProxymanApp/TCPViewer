//
//  DeviceCaptureViewModel.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

protocol DeviceCaptureViewModelDelegate: AnyObject {
    func deviceCaptureViewModelDidChange(_ viewModel: DeviceCaptureViewModel)
    /// The device's `rviN` interface is up: add it to the live capture.
    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didPrepareInterface interfaceName: String, for device: IOSDevice)
    /// Stop capturing the device on `interfaceName`; the rest of the capture carries on.
    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestStopCaptureOn interfaceName: String)
    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestPacketsFor device: IOSDevice)
}

/// Drives the Device page: follows the shared device monitor, walks a device through Developer Mode's restart,
/// and starts or stops its capture interface.
final class DeviceCaptureViewModel {
    /// How long the guide waits for a device that left mid-walkthrough (Developer Mode restarts it).
    static let restartPatience: TimeInterval = 5 * 60

    /// The device followed through turning on Developer Mode.
    private struct Walkthrough: Equatable {
        var device: IOSDevice
        var leftAt: Date?
        var restarted = false
    }

    private struct LiveCapture: Equatable {
        var interfaceIDs: Set<String> = []
        var isCapturing = false
    }

    weak var delegate: DeviceCaptureViewModelDelegate?
    private(set) var stage: DeviceCaptureStage = .loading
    private(set) var devices: [IOSDevice] = []
    private(set) var selectedUDID: String?

    private let monitor: IOSDeviceMonitor
    private let service: IOSDeviceServicing
    private let notificationCenter: NotificationCenter
    private let now: () -> Date
    private var observer: NSObjectProtocol?
    private var inventory: IOSDeviceInventory?
    private var walkthrough: Walkthrough?
    private var startingUDID: String?
    private var failure: (udid: String, message: String)?
    /// The rvi interface started for each device, by UDID.
    private var interfaces: [String: String] = [:]
    private var liveCapture = LiveCapture()
    private var isActive = false

    init(
        monitor: IOSDeviceMonitor = .shared,
        service: IOSDeviceServicing = IOSDeviceService.shared,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.monitor = monitor
        self.service = service
        self.notificationCenter = notificationCenter
        self.now = now
        observer = notificationCenter.addObserver(forName: IOSDeviceMonitor.didChangeNotification, object: monitor, queue: .main) { [weak self] _ in
            guard let self, let inventory = self.monitor.inventory else { return }
            self.apply(inventory)
        }
        if let inventory = monitor.inventory { apply(inventory) }
    }

    deinit {
        if let observer { notificationCenter.removeObserver(observer) }
        if isActive { monitor.setWantsDetails(false) }
    }

    // While the page is on screen the monitor reads trust and Developer Mode on every poll.
    func setActive(_ isActive: Bool) {
        guard isActive != self.isActive else { return }
        self.isActive = isActive
        monitor.setWantsDetails(isActive)
    }

    func refresh() {
        monitor.refresh()
    }

    func apply(_ inventory: IOSDeviceInventory) {
        self.inventory = inventory
        devices = inventory.devices
        if let failure, !devices.contains(where: { $0.udid == failure.udid }) { self.failure = nil }
        followWalkthrough(devices)
        recomputeStage()
    }

    /// Mirrors the app's live capture: the interfaces it reads and whether it's running.
    func updateLiveCapture(capturingInterfaceIDs: Set<String>, isCapturing: Bool) {
        let capture = LiveCapture(interfaceIDs: capturingInterfaceIDs, isCapturing: isCapturing)
        guard capture != liveCapture else { return }
        liveCapture = capture
        recomputeStage()
    }

    /// Whether this page started the device's interface and the live capture reads it, shown or not.
    /// The capture reports the device by its capture identifier, not by the rviN it reads.
    func isCapturing(udid: String) -> Bool {
        interfaces[udid] != nil && liveCapture.isCapturing &&
            liveCapture.interfaceIDs.contains(PacketSourceDevice.captureIdentifier(udid: udid))
    }

    /// Shows this device's page, e.g. after its row in the sidebar was clicked.
    func selectDevice(udid: String) {
        guard udid != selectedUDID else { return }
        selectedUDID = udid
        recomputeStage()
    }

    // Starts the shown device; a device that isn't ready keeps its guide step (e.g. Trust or Developer Mode).
    func startCapture() {
        guard stage.canStartCapture, let device = stage.device, startingUDID == nil else { return }
        startingUDID = device.udid
        failure = nil
        recomputeStage()
        service.startRemoteInterface(for: device) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let interfaceName):
                self.interfaces[device.udid] = interfaceName
                self.delegate?.deviceCaptureViewModel(self, didPrepareInterface: interfaceName, for: device)
            case .failure(let error):
                self.captureDidFail(message: error.message)
            }
        }
    }

    /// The app added (or failed to add) the device's interface to the live capture.
    func captureDidStart() {
        startingUDID = nil
        recomputeStage()
    }

    func captureDidFail(message: String) {
        if let udid = startingUDID ?? selectedUDID { failure = (udid, message) }
        startingUDID = nil
        recomputeStage()
    }

    func stopCapture() {
        guard case .capturing(let device, let interfaceName) = stage else { return }
        delegate?.deviceCaptureViewModel(self, didRequestStopCaptureOn: interfaceName)
        interfaces[device.udid] = nil
        service.stopRemoteInterface(udid: device.udid)
        recomputeStage()
    }

    func showPackets() {
        guard case .capturing(let device, _) = stage else { return }
        delegate?.deviceCaptureViewModel(self, didRequestPacketsFor: device)
    }

    // MARK: Stage

    // Starts following a device once the guide shows it needing Developer Mode; when it leaves, it's restarting.
    private func followWalkthrough(_ devices: [IOSDevice]) {
        if var walk = walkthrough {
            if let current = devices.first(where: { $0.udid == walk.device.udid }) {
                if walk.leftAt != nil {
                    walk.leftAt = nil
                    walk.restarted = true
                }
                walk.device = current
                walkthrough = current.developerMode == .disabled ? walk : nil
            } else if let leftAt = walk.leftAt {
                if now().timeIntervalSince(leftAt) > Self.restartPatience { walkthrough = nil }
            } else {
                walk.leftAt = now()
                walkthrough = walk
            }
        }
        if walkthrough == nil, let device = selectedDevice(in: devices),
           IOSDeviceSupport.issue(for: device) == .developerModeOff {
            walkthrough = Walkthrough(device: device)
        }
    }

    private func selectedDevice(in devices: [IOSDevice]) -> IOSDevice? {
        devices.first { $0.udid == selectedUDID } ?? devices.first
    }

    private func recomputeStage() {
        let previous = stage
        stage = makeStage()
        selectedUDID = stage.device?.udid ?? selectedUDID
        if stage != previous { delegate?.deviceCaptureViewModelDidChange(self) }
    }

    private func makeStage() -> DeviceCaptureStage {
        guard let inventory else { return .loading }
        guard inventory.tools == .ready else { return .toolsMissing(inventory.tools) }
        guard let device = selectedDevice(in: devices) else {
            if let walkthrough, let leftAt = walkthrough.leftAt, now().timeIntervalSince(leftAt) <= Self.restartPatience {
                return .restarting(walkthrough.device)
            }
            return .waiting
        }
        if let interfaceName = interfaces[device.udid], isCapturing(udid: device.udid) {
            return .capturing(device, interfaceName: interfaceName)
        }
        if startingUDID == device.udid { return .starting(device) }
        if let failure, failure.udid == device.udid { return .failed(device, message: failure.message) }
        switch IOSDeviceSupport.issue(for: device) {
        case .developerModeOff:
            let afterRestart = walkthrough?.device.udid == device.udid && walkthrough?.restarted == true
            return .developerMode(device, afterRestart: afterRestart)
        case .some(let issue):
            return .issue(device, issue)
        case nil:
            return .ready(device)
        }
    }
}
