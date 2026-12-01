//
//  DeviceCaptureProgress.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation

/// Where one device's capture stands, as MCP and tcpviewer-cli report it.
enum DeviceCaptureProgress: Equatable {
    /// Ready to start, or stopped.
    case idle
    case starting
    case capturing
    /// The user has to fix something first (trust, Developer Mode, USB debugging, root, Xcode or adb).
    case blocked(String)
    case failed(String)
}

/// Why automation couldn't start or stop a device's capture, in the guide's words.
struct DeviceCaptureError: LocalizedError, Equatable {
    let message: String

    var errorDescription: String? { message }
}

// The codes and sentences automation returns for each step the Device page's guide walks the user through.
extension IOSDeviceIssue {
    var code: String {
        switch self {
        case .notTrusted: "not_trusted"
        case .osTooOld: "os_too_old"
        case .developerModeOff: "developer_mode_off"
        }
    }

    func message(for device: IOSDevice) -> String {
        switch self {
        case .notTrusted:
            "Unlock \(device.name) and tap Trust when it asks whether to trust this Mac."
        case .osTooOld(let version):
            "\(device.platformName) \(version) isn't supported: capturing \(device.name) needs \(device.platformName) \(IOSDeviceSupport.minimumMajorVersion) or later."
        case .developerModeOff:
            "Turn on Developer Mode on \(device.name) in Settings › Privacy & Security, then restart it."
        }
    }
}

extension IOSDeviceInventory.Tools {
    var code: String {
        switch self {
        case .ready: "ready"
        case .xcodeMissing: "xcode_missing"
        case .xcodeNotSetUp: "xcode_not_set_up"
        case .devicectlFailed: "devicectl_failed"
        }
    }

    /// Why iPhones and iPads can't be captured yet; nil when Xcode's tools are ready.
    var message: String? {
        switch self {
        case .ready: nil
        case .xcodeMissing: "Install Xcode to capture iPhones and iPads."
        case .xcodeNotSetUp: "Open Xcode once so it installs its device support."
        case .devicectlFailed(let output): "Xcode's devicectl failed: \(output)"
        }
    }
}

extension AndroidDeviceIssue {
    var code: String {
        switch self {
        case .unauthorized: "usb_debugging_not_allowed"
        case .offline: "offline"
        case .wireless: "wifi_debugging"
        case .needsRoot: "needs_root"
        case .unavailable: "unavailable"
        }
    }

    func message(for device: AndroidDevice) -> String {
        switch self {
        case .unauthorized:
            "Unlock \(device.name) and tap Allow when it asks to allow USB debugging from this Mac."
        case .offline:
            "adb can't reach \(device.name) right now. Unplug it and plug it back in, or restart the emulator."
        case .wireless:
            "\(device.name) is connected through Wi-Fi debugging, where tcpdump would capture its own adb traffic. Plug it in with a USB cable."
        case .needsRoot:
            "Only root can capture packets on Android, and \(device.name) has no su. Use an emulator with a Google APIs system image (not Google Play), or a rooted phone."
        case .unavailable(let state):
            "adb reports \(device.name) as \"\(state)\"."
        }
    }
}

extension AndroidDeviceInventory.Tools {
    var code: String {
        switch self {
        case .ready: "ready"
        case .adbMissing: "adb_missing"
        case .serverNotRunning: "adb_server_not_running"
        }
    }

    /// Why Android devices can't be listed or captured; nil when adb is ready.
    var message: String? {
        switch self {
        case .ready: nil
        case .adbMissing: "Install Android's Platform Tools (adb) to capture Android devices."
        case .serverNotRunning: "adb's server isn't running, so Android devices aren't listed."
        }
    }
}

extension DeviceCaptureStage {
    // The guide's stage for its shown device, as automation sees that device's capture.
    var captureProgress: DeviceCaptureProgress {
        switch self {
        case .loading, .starting: .starting
        case .toolsMissing(let tools): .blocked(tools.message ?? "Xcode's device tools aren't ready.")
        case .waiting: .blocked("No iPhone or iPad is connected over USB.")
        case .issue(let device, let issue): .blocked(issue.message(for: device))
        case .developerMode(let device, _): .blocked(IOSDeviceIssue.developerModeOff.message(for: device))
        case .restarting(let device): .blocked("\(device.name) is restarting to turn on Developer Mode.")
        case .ready: .idle
        case .capturing: .capturing
        case .failed(_, let message): .failed(message)
        }
    }
}

extension AndroidCaptureStage {
    // The Android guide's stage for its shown device, as automation sees that device's capture.
    var captureProgress: DeviceCaptureProgress {
        switch self {
        case .loading, .starting: .starting
        case .adbMissing: .blocked(AndroidDeviceInventory.Tools.adbMissing.message ?? "adb is missing.")
        case .waiting: .blocked("No Android device is connected.")
        case .issue(let device, let issue): .blocked(issue.message(for: device))
        case .ready: .idle
        case .capturing: .capturing
        case .failed(_, let message): .failed(message)
        }
    }
}
