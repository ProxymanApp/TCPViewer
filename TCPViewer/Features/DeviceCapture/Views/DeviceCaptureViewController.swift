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
    /// Add the device's interface to the live capture; call `captureDidStart` or `captureDidFail` when done.
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestCaptureOn interfaceName: String, for device: IOSDevice)
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestStopCaptureOn interfaceName: String)
    func deviceCaptureViewController(_ controller: DeviceCaptureViewController, didRequestPacketsFor interfaceName: String)
}

/// The Device page: hosts the SwiftUI connection guide and turns its buttons into capture requests.
final class DeviceCaptureViewController: NSViewController {
    weak var delegate: DeviceCaptureViewControllerDelegate?

    private let viewModel: DeviceCaptureViewModel
    private var hostingController: NSHostingController<DeviceCaptureGuideView>?
    /// Xcode in the Mac App Store app, which always offers the latest release.
    private static let xcodeAppStoreURL = URL(string: "macappstore://apps.apple.com/app/id497799835")!

    init(viewModel: DeviceCaptureViewModel = DeviceCaptureViewModel()) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
        viewModel.delegate = self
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
        NSLayoutConstraint.activate([
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hostingController = controller
    }

    // Poll for devices only while the page is shown, and mirror the app's live capture into the guide.
    func render(snapshot: NetworkInspectorSnapshot) {
        // The capture reads its selected interface plus the attached devices; `activeInterfaceID` is only this Mac's route.
        let session = snapshot.base.sessionState
        let interfaces = Set(session.health.attachedInterfaceIDs + [session.selectedInterfaceID].compactMap { $0 })
        viewModel.updateLiveCapture(
            capturingInterfaceIDs: interfaces,
            isCapturing: [.starting, .running, .paused].contains(session.phase)
        )
        viewModel.setActive(snapshot.workspaceMode == .device)
    }

    func suspend() {
        viewModel.setActive(false)
    }

    func captureDidStart() {
        viewModel.captureDidStart()
    }

    /// Shows the device chosen in the sidebar.
    func selectDevice(udid: String) {
        viewModel.selectDevice(udid: udid)
    }

    func captureDidFail(message: String) {
        viewModel.captureDidFail(message: message)
    }

    private func renderGuide() {
        hostingController?.rootView = makeGuideView()
    }

    private func makeGuideView() -> DeviceCaptureGuideView {
        DeviceCaptureGuideView(
            model: DeviceCaptureGuideModel(stage: viewModel.stage, devices: viewModel.devices, selectedUDID: viewModel.selectedUDID),
            actions: DeviceCaptureGuideActions(
                startCapture: { [weak self] in self?.viewModel.startCapture() },
                stopCapture: { [weak self] in self?.viewModel.stopCapture() },
                showPackets: { [weak self] in self?.viewModel.showPackets() },
                reconnect: { [weak self] in self?.viewModel.refresh() },
                selectDevice: { [weak self] udid in self?.viewModel.selectDevice(udid: udid) },
                openXcode: { Self.openXcode() },
                downloadXcode: { NSWorkspace.shared.open(Self.xcodeAppStoreURL) }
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

    func deviceCaptureViewModel(_ viewModel: DeviceCaptureViewModel, didRequestPacketsFor interfaceName: String) {
        delegate?.deviceCaptureViewController(self, didRequestPacketsFor: interfaceName)
    }
}
