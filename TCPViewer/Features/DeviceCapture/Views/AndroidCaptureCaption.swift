//
//  AndroidCaptureCaption.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import SwiftUI

/// The Android guide's caption under the picture: USB debugging, Allow, root, then capture.
struct AndroidCaptureCaption: View {
    let stage: AndroidCaptureStage
    let actions: DeviceCaptureGuideActions

    var body: some View {
        GuideCaption(title: title, detail: detail, footnote: footnote, waitingLabel: waitingLabel) { buttons }
    }

    private var title: String {
        switch stage {
        case .loading: "Looking for Devices…"
        case .adbMissing: "Install Android's Platform Tools"
        case .waiting: "Connect an Android Device"
        case .issue(let device, .unauthorized): "Allow USB Debugging on \(device.name)"
        case .issue(let device, .offline): "\(device.name) Is Offline"
        case .issue(let device, .wireless): "Connect \(device.name) with a Cable"
        case .issue(let device, .needsRoot): "\(device.name) Needs Root"
        case .issue(let device, .unavailable): "\(device.name) Isn't Ready"
        case .ready(let device): "\(device.name) Is Ready"
        case .starting(let device): "Starting Capture on \(device.name)…"
        case .capturing(let device, _): "Capturing \(device.name)"
        case .failed: "Couldn't Start Capturing"
        }
    }

    private var detail: String? {
        switch stage {
        case .loading:
            nil
        case .adbMissing:
            "TCP Viewer reaches Android devices through adb. Install Android Studio, or only the platform tools (brew install android-platform-tools), then check again."
        case .waiting:
            "Turn on USB debugging: in Settings › About phone, tap Build number seven times, then turn on Settings › System › Developer options › USB debugging. Plug the phone in and tap Allow. A running emulator shows up on its own."
        case .issue(let device, .unauthorized):
            "Unlock \(device.name) and tap Allow when it asks to allow USB debugging. No prompt? Unplug the cable and plug it back in."
        case .issue:
            issueDetail
        case .ready(let device):
            [device.isEmulator ? "Emulator" : device.model, device.osVersion.map { "Android \($0)" }].compactMap { $0 }.joined(separator: " · ")
        case .starting:
            "Starting tcpdump on the device. If it asks for root access, tap Grant."
        case .capturing(let device, _):
            "TCP, UDP and every other packet on \(device.name)'s network interfaces shows up in Packets."
        case .failed(_, let message):
            message
        }
    }

    private var issueDetail: String? {
        guard case .issue(let device, let issue) = stage else { return nil }
        return switch issue {
        case .unauthorized: nil
        case .offline: "adb can't reach \(device.name) right now. Unplug it and plug it back in, or restart the emulator."
        case .wireless: "It's connected through Wi-Fi debugging, where tcpdump would capture its own adb traffic. Plug it in with a USB cable."
        case .needsRoot: "Only root can capture packets on Android, and \(device.name) has no su. Use an emulator with a Google APIs system image (not Google Play), or a rooted phone."
        case .unavailable(let state): "adb reports it as “\(state)”. Unplug it and plug it back in."
        }
    }

    private var footnote: String? {
        switch stage {
        case .waiting: "Capturing needs root: an emulator with a Google APIs image, or a rooted phone."
        case .ready: "TCP Viewer runs tcpdump as root on the device; a rooted phone may ask you to tap Grant."
        default: nil
        }
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .adbMissing:
            HStack(spacing: 10) {
                Button("Download Platform Tools", action: actions.downloadPlatformTools)
                    .buttonStyle(.borderedProminent)
                    .help("Opens Android's platform tools page")
                Button("Check Again", action: actions.reconnect)
            }
        case .issue(_, .offline), .issue(_, .needsRoot), .issue(_, .unavailable), .issue(_, .wireless):
            Button("Check Again", action: actions.reconnect)
        case .ready:
            Button(action: actions.startCapture) {
                Label("Start Capturing", systemImage: "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        case .capturing:
            HStack(spacing: 10) {
                Button("Show Packets", action: actions.showPackets)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button("Stop Capture", action: actions.stopCapture)
            }
        case .failed:
            Button("Try Again", action: actions.startCapture)
                .buttonStyle(.borderedProminent)
        default:
            EmptyView()
        }
    }

    private var waitingLabel: String? {
        switch stage {
        case .issue(let device, .unauthorized): "Waiting for \(device.name)…"
        case .starting: "Starting…"
        default: nil
        }
    }
}
