//
//  AndroidDeviceModels.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// An Android phone, tablet or emulator that adb lists.
struct AndroidDevice: Equatable {
    enum ConnectionState: Equatable {
        /// USB debugging is allowed: adb can run commands on it.
        case ready
        /// Waiting for the user to tap Allow on the USB debugging prompt.
        case unauthorized
        case offline
        /// Any other adb state ("no permissions", "recovery", "sideload"…), as adb names it.
        case other(String)
    }

    /// How a command gets root on the device, which tcpdump needs.
    enum RootAccess: Equatable {
        /// adbd itself runs as root (`adb root` on an emulator or a userdebug build).
        case adbd
        /// An `su` binary is there: the emulator's own (`su 0`) or Magisk's (`su -c`), tried when capture starts.
        case su
        case none
        /// Not checked yet: the device isn't ready, or its check failed.
        case unknown
    }

    /// adb's serial: a USB serial number, or `emulator-5554` for an emulator.
    let serial: String
    var connectionState: ConnectionState
    /// Over a USB cable (adb lists a `usb:` port); emulators and Wi-Fi debugging have none.
    var isUSB: Bool
    /// The user's name for it, the emulator's AVD name, or its model.
    var name: String
    var model: String?
    var osVersion: String?
    var rootAccess: RootAccess = .unknown

    var isEmulator: Bool { serial.hasPrefix("emulator-") }
    /// The capture's interface ID; its packets carry it, so the sidebar and Device column know them.
    var interfaceID: String { AndroidDevice.interfaceID(serial: serial) }

    static let interfaceIDPrefix = "adb:"

    static func interfaceID(serial: String) -> String { interfaceIDPrefix + serial }
}

/// Why a listed device can't be captured yet, with the fix the guide shows.
enum AndroidDeviceIssue: Equatable {
    case unauthorized
    case offline
    /// Wi-Fi debugging: tcpdump would capture its own adb traffic, so only USB and emulators are offered.
    case wireless
    case needsRoot
    case unavailable(String)

    // Authorization first (nothing else can be read before it), then the link, then root.
    static func issue(for device: AndroidDevice) -> AndroidDeviceIssue? {
        switch device.connectionState {
        case .unauthorized: return .unauthorized
        case .offline: return .offline
        case .other(let state): return .unavailable(state)
        case .ready: break
        }
        if !device.isUSB, !device.isEmulator { return .wireless }
        if device.rootAccess == .none { return .needsRoot }
        return nil
    }
}

/// What the Mac has for Android capture: adb and the devices it lists.
struct AndroidDeviceInventory: Equatable {
    enum Tools: Equatable {
        case ready
        /// No adb in Android Studio's SDK, ANDROID_HOME or Homebrew.
        case adbMissing
        /// adb is installed but its server isn't running; it starts when the Device page asks for it.
        case serverNotRunning
    }

    var tools: Tools
    var devices: [AndroidDevice]

    static let empty = AndroidDeviceInventory(tools: .ready, devices: [])
}

/// What the Device page shows for Android, in the order a user moves through it.
enum AndroidCaptureStage: Equatable {
    case loading
    case adbMissing
    /// adb lists no device.
    case waiting
    case issue(AndroidDevice, AndroidDeviceIssue)
    case ready(AndroidDevice)
    case starting(AndroidDevice)
    case capturing(AndroidDevice, interfaceID: String)
    case failed(AndroidDevice, message: String)

    var device: AndroidDevice? {
        switch self {
        case .loading, .adbMissing, .waiting: nil
        case .issue(let device, _), .ready(let device), .starting(let device), .capturing(let device, _),
             .failed(let device, _): device
        }
    }

    /// The guide offers Start Capturing (or Try Again) only here.
    var canStartCapture: Bool {
        switch self {
        case .ready, .failed: true
        default: false
        }
    }
}
