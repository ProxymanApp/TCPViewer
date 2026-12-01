//
//  DeviceCaptureViewController.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import AppKit
import PcapPlusPlusCore
import SwiftUI

protocol DeviceCaptureViewControllerDelegate: AnyObject {
    /// Add the device's interface to the live capture; call `captureDidStart(for:)` or `captureDidFail(for:message:)` when done.
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestCaptureOn interfaceName: String, for device: IOSDevice)
    /// Add the Android device's tcpdump stream to the live capture as `interfaceID`; the capture owns `stream`.
    /// Call `captureDidStart(for:)` or `captureDidFail(for:message:)` when done.
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestCaptureOf stream: FileHandle,
                                     interfaceID: String, for device: AndroidDevice)
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestStopCaptureOn interfaceName: String)
    /// Show the packets of this iPhone or Android device.
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestPacketsFor device: PacketSourceDevice)
}

/// The Device page: an iPhone / Android switch over the SwiftUI connection guide, whose buttons it turns into
/// capture requests for the guide on screen.
final class DeviceCaptureViewController: NSViewController {
    weak var delegate: DeviceCaptureViewControllerDelegate?

    private let viewModel: DeviceCaptureViewModel
    private let androidViewModel: AndroidCaptureViewModel
    private var hostingController: NSHostingController<DeviceCaptureGuideView>?
    private let platformControl = NSSegmentedControl(labels: ["iPhone & iPad", "Android"], trackingMode: .selectOne, target: nil, action: nil)
    /// The guide the user picked; until then iPhone, or Android when only Android devices are plugged in.
    private var chosenPlatform: DeviceCapturePlatform?
    private var isPageVisible = false
    /// Xcode in the Mac App Store app, which always offers the latest release.
    private static let xcodeAppStoreURL = URL(string: "macappstore://apps.apple.com/app/id497799835")!
    private static let platformToolsURL = URL(string: "https://developer.android.com/tools/releases/platform-tools")!

    init(viewModel: DeviceCaptureViewModel = DeviceCaptureViewModel(), androidViewModel: AndroidCaptureViewModel = AndroidCaptureViewModel()) {
        self.viewModel = viewModel
        self.androidViewModel = androidViewModel
        super.init(nibName: nil, bundle: nil)
        viewModel.delegate = self
        androidViewModel.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView()
        let controller = NSHostingController(rootView: makeGuideView())
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(controller)
        view.addSubview(controller.view)

        platformControl.target = self
        platformControl.action = #selector(platformControlChanged(_:))
        platformControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(platformControl)

        NSLayoutConstraint.activate([
            platformControl.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            platformControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: platformControl.bottomAnchor, constant: 8),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingController = controller
        renderPlatformControl()
    }

    // Poll for devices only while the page is shown, and mirror the app's live capture into both guides.
    func render(snapshot: NetworkInspectorSnapshot) {
        // The capture reads its selected interface plus the attached devices; `activeInterfaceID` is only this Mac's route.
        let session = snapshot.base.sessionState
        let interfaces = Set(session.health.attachedInterfaceIDs + [session.selectedInterfaceID].compactMap { $0 })
        let isCapturing = [.starting, .running, .paused].contains(session.phase)
        viewModel.updateLiveCapture(capturingInterfaceIDs: interfaces, isCapturing: isCapturing)
        androidViewModel.updateLiveCapture(capturingInterfaceIDs: interfaces, isCapturing: isCapturing)
        isPageVisible = snapshot.workspaceMode == .device
        applyActivity()
    }

    func suspend() {
        isPageVisible = false
        applyActivity()
    }

    // Each result names its device, so an iPhone's and an Android device's starts can overlap.
    func captureDidStart(for device: PacketSourceDevice) {
        if device.kind == .android {
            androidViewModel.captureDidStart(serial: device.id)
        } else {
            viewModel.captureDidStart()
        }
    }

    /// Shows the device chosen in the sidebar: an iPhone's UDID or an Android device's serial.
    func selectDevice(id: String) {
        if androidViewModel.knowsDevice(serial: id) {
            chosenPlatform = .android
            androidViewModel.selectDevice(serial: id)
        } else {
            chosenPlatform = .apple
            viewModel.selectDevice(udid: id)
        }
        platformDidChange()
    }

    /// Whether this tab captures the device now: an iPhone's UDID or an Android device's serial.
    func isCapturing(deviceID: String) -> Bool {
        viewModel.isCapturing(udid: deviceID) || androidViewModel.isCapturing(serial: deviceID)
    }

    /// Where the device's capture stands, for automation waiting on a start or stop. The guides track one device
    /// each, so a device the guide no longer shows (the user picked another) reads as still starting.
    func captureProgress(deviceID: String) -> DeviceCaptureProgress {
        if isCapturing(deviceID: deviceID) { return .capturing }
        if androidViewModel.knowsDevice(serial: deviceID) {
            return androidViewModel.stage.device?.serial == deviceID ? androidViewModel.stage.captureProgress : .starting
        }
        if viewModel.devices.contains(where: { $0.udid == deviceID }) {
            return viewModel.stage.device?.udid == deviceID ? viewModel.stage.captureProgress : .starting
        }
        return .blocked("No connected device has the ID \(deviceID).")
    }

    /// Shows the device's guide and starts capturing it when the guide would offer Start; otherwise the
    /// guide shows the step in the way (Trust, Developer Mode, USB debugging…).
    func startCapture(deviceID: String) {
        guard showDevice(id: deviceID) else { return }
        platform == .android ? androidViewModel.startCapture() : viewModel.startCapture()
    }

    /// Stops capturing the device, the same as its guide's Stop Capture button.
    func stopCapture(deviceID: String) {
        guard showDevice(id: deviceID) else { return }
        platform == .android ? androidViewModel.stopCapture() : viewModel.stopCapture()
    }

    // A device that left falls back to the first one plugged in: say so, so another device isn't started or stopped.
    private func showDevice(id: String) -> Bool {
        selectDevice(id: id)
        return platform == .android ? androidViewModel.stage.device?.serial == id : viewModel.stage.device?.udid == id
    }

    func captureDidFail(for device: PacketSourceDevice, message: String) {
        if device.kind == .android {
            androidViewModel.captureDidFail(serial: device.id, message: message)
        } else {
            viewModel.captureDidFail(message: message)
        }
    }

    private var platform: DeviceCapturePlatform {
        chosenPlatform ?? (viewModel.devices.isEmpty && !androidViewModel.devices.isEmpty ? .android : .apple)
    }

    // Only the guide on screen polls for details (devicectl) or keeps adb's server running.
    private func applyActivity() {
        viewModel.setActive(isPageVisible && platform == .apple)
        androidViewModel.setActive(isPageVisible && platform == .android)
    }

    @objc private func platformControlChanged(_ sender: NSSegmentedControl) {
        chosenPlatform = sender.selectedSegment == 1 ? .android : .apple
        platformDidChange()
    }

    private func platformDidChange() {
        applyActivity()
        renderGuide()
    }

    private func renderPlatformControl() {
        platformControl.selectedSegment = platform == .android ? 1 : 0
    }

    private func renderGuide() {
        renderPlatformControl()
        hostingController?.rootView = makeGuideView()
    }

    // The guide's buttons act on the guide on screen.
    private func makeGuideView() -> DeviceCaptureGuideView {
        let isAndroid = platform == .android
        return DeviceCaptureGuideView(
            model: DeviceCaptureGuideModel(
                platform: platform,
                stage: viewModel.stage,
                devices: viewModel.devices,
                selectedUDID: viewModel.selectedUDID,
                androidStage: androidViewModel.stage,
                androidDevices: androidViewModel.devices
            ),
            actions: DeviceCaptureGuideActions(
                startCapture: { [weak self] in isAndroid ? self?.androidViewModel.startCapture() : self?.viewModel.startCapture() },
                stopCapture: { [weak self] in isAndroid ? self?.androidViewModel.stopCapture() : self?.viewModel.stopCapture() },
                showPackets: { [weak self] in isAndroid ? self?.androidViewModel.showPackets() : self?.viewModel.showPackets() },
                reconnect: { [weak self] in isAndroid ? self?.androidViewModel.refresh() : self?.viewModel.refresh() },
                selectDevice: { [weak self] id in
                    isAndroid ? self?.androidViewModel.selectDevice(serial: id) : self?.viewModel.selectDevice(udid: id)
                },
                openXcode: { Self.openXcode() },
                downloadXcode: { NSWorkspace.shared.open(Self.xcodeAppStoreURL) },
                downloadPlatformTools: { NSWorkspace.shared.open(Self.platformToolsURL) }
            )
        )
    }

    // Xcode wherever it's installed; the App Store page when there is none.
    private static func openXcode() {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: IOSDeviceService.xcodeBundleIdentifier) else {
            workspace.open(xcodeAppStoreURL)
            return
        }
        workspace.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

extension DeviceCaptureViewController: DeviceCaptureViewModelDelegate {
    func deviceCaptureViewModelDidChange(_ viewModel: DeviceCaptureViewModel) {
        renderGuide()
    }

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didPrepareInterface interfaceName: String, for device: IOSDevice) {
        delegate?.deviceCaptureViewController(self, didRequestCaptureOn: interfaceName, for: device)
    }

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestStopCaptureOn interfaceName: String) {
        delegate?.deviceCaptureViewController(self, didRequestStopCaptureOn: interfaceName)
    }

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestPacketsFor device: IOSDevice) {
        delegate?.deviceCaptureViewController(self, didRequestPacketsFor: PacketSourceDevice(device))
    }
}

extension DeviceCaptureViewController: AndroidCaptureViewModelDelegate {
    func androidCaptureViewModelDidChange(_ viewModel: AndroidCaptureViewModel) {
        // The automatic guide can switch to Android when the first Android device appears.
        applyActivity()
        renderGuide()
    }

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didPrepareStream stream: FileHandle,
                                 interfaceID: String, for device: AndroidDevice) {
        delegate?.deviceCaptureViewController(self, didRequestCaptureOf: stream, interfaceID: interfaceID, for: device)
    }

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestStopCaptureOn interfaceID: String) {
        delegate?.deviceCaptureViewController(self, didRequestStopCaptureOn: interfaceID)
    }

    func androidCaptureViewModel(_ viewModel: AndroidCaptureViewModel, didRequestPacketsFor device: AndroidDevice) {
        delegate?.deviceCaptureViewController(self, didRequestPacketsFor: PacketSourceDevice(device))
    }
}
