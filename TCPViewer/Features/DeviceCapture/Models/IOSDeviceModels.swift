//
//  IOSDeviceModels.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// An iPhone or iPad plugged into this Mac over USB, as usbmuxd and CoreDevice (`devicectl`) see it.
struct IOSDevice: Equatable {
    enum DeveloperMode: Equatable {
        case enabled
        case disabled
        case unknown
    }

    let udid: String
    var name: String
    /// Marketing name, such as "iPhone 17 Pro Max"; nil until the device trusts this Mac.
    var modelName: String?
    var isIPad: Bool
    var osVersion: String?
    var developerMode: DeveloperMode
    /// This Mac and the device trust each other (the user tapped Trust).
    var isPaired: Bool

    var kindName: String { isIPad ? "iPad" : "iPhone" }
    var platformName: String { isIPad ? "iPadOS" : "iOS" }
}

/// Why a plugged-in device can't be captured yet, with the fix the guide shows.
enum IOSDeviceIssue: Equatable {
    case notTrusted
    case osTooOld(version: String)
    case developerModeOff
}

/// The iOS releases TCP Viewer captures from: iOS 27 is the first release this feature supports.
enum IOSDeviceSupport {
    static let minimumMajorVersion = 27

    static func majorVersion(_ version: String?) -> Int? {
        version?.split(separator: ".").first.flatMap { Int($0) }
    }

    static func isTooOld(_ version: String?) -> Bool {
        guard let major = majorVersion(version) else { return false }
        return major < minimumMajorVersion
    }

    // Trust comes first (nothing else can be read before it), then the iOS version, then Developer Mode.
    static func issue(for device: IOSDevice) -> IOSDeviceIssue? {
        if !device.isPaired { return .notTrusted }
        if let version = device.osVersion, isTooOld(version) { return .osTooOld(version: version) }
        if device.developerMode == .disabled { return .developerModeOff }
        return nil
    }
}

/// What the Mac has for device capture: Xcode's tools and the devices on USB.
struct IOSDeviceInventory: Equatable {
    enum Tools: Equatable {
        case ready
        /// No Xcode (devicectl), or Xcode was never opened so its device support (rvictl) isn't installed.
        case xcodeMissing
        case xcodeNotSetUp
        /// devicectl ran but failed (e.g. Xcode's license or first-launch setup is pending); its message.
        case devicectlFailed(String)
    }

    var tools: Tools
    var devices: [IOSDevice]
    /// What usbmuxd listed on USB, so a quick poll can tell whether anything changed.
    var usbSerials: [String] = []

    static let empty = IOSDeviceInventory(tools: .ready, devices: [])
}

/// What the Device page shows, in the order a user moves through it.
enum DeviceCaptureStage: Equatable {
    /// Looking for devices the first time the page opens.
    case loading
    case toolsMissing(IOSDeviceInventory.Tools)
    /// No iPhone or iPad on USB.
    case waiting
    case issue(IOSDevice, IOSDeviceIssue)
    /// Developer Mode is off; `afterRestart` once it came back from the restart (only the last step is left).
    case developerMode(IOSDevice, afterRestart: Bool)
    /// The device left while turning on Developer Mode, which restarts it.
    case restarting(IOSDevice)
    case ready(IOSDevice)
    case starting(IOSDevice)
    case capturing(IOSDevice, interfaceName: String)
    case failed(IOSDevice, message: String)

    var device: IOSDevice? {
        switch self {
        case .loading, .toolsMissing, .waiting: nil
        case .issue(let device, _), .developerMode(let device, _), .restarting(let device), .ready(let device),
             .starting(let device), .capturing(let device, _), .failed(let device, _): device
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
