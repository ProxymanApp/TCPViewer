//
//  TCPViewerMCPDeviceCapture.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation

/// What list_devices reports: both device monitors' inventories and the devices the target tab captures.
struct TCPViewerMCPDeviceList: Equatable {
    var iOS: IOSDeviceInventory?
    var android: AndroidDeviceInventory?
    var capturingDeviceIDs: Set<String> = []

    /// Every listed device's ID (UDID or adb serial), iPhones and iPads first, as the sidebar orders them.
    var deviceIDs: [String] {
        (iOS?.devices.map(\.udid) ?? []) + (android?.devices.map(\.serial) ?? [])
    }
}

enum TCPViewerMCPDeviceCapture {
    /// Longest wait for both monitors' fresh reads before list_devices answers with what they have.
    static let refreshTimeout: TimeInterval = 10

    // Read both device lists now (starting adb's server so Android devices show), then complete once on main.
    static func refreshInventories(
        iOSMonitor: IOSDeviceMonitor = .shared,
        androidMonitor: AndroidDeviceMonitor = .shared,
        timeout: TimeInterval = refreshTimeout,
        completion: @escaping (IOSDeviceInventory?, AndroidDeviceInventory?) -> Void
    ) {
        var remaining = 2
        var isFinished = false
        let finish = {
            guard !isFinished else { return }
            isFinished = true
            completion(iOSMonitor.inventory, androidMonitor.inventory)
        }
        let readDone = {
            remaining -= 1
            if remaining == 0 { finish() }
        }
        iOSMonitor.refresh(completion: readDone)
        androidMonitor.refresh(startingServer: true, completion: readDone)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: finish)
    }

    // One JSON object per device with a single `status` that is "ready" when start_device_capture can start it.
    static func data(_ list: TCPViewerMCPDeviceList) -> [String: TCPViewerMCPValue] {
        let appleTools = list.iOS?.tools ?? .ready
        let androidTools = list.android?.tools ?? .ready
        let iPhones = (list.iOS?.devices ?? []).map { device -> TCPViewerMCPValue in
            let issue = IOSDeviceSupport.issue(for: device)
            var value: [String: TCPViewerMCPValue] = [
                "id": .string(device.udid),
                "name": .string(device.name),
                "kind": .string(device.isIPad ? "ipad" : "iphone"),
                "platform": .string(device.platformName),
                "os_version": device.osVersion.map(TCPViewerMCPValue.string) ?? .null,
                "model": device.modelName.map(TCPViewerMCPValue.string) ?? .null,
                "connection": .string("usb"),
                "status": .string(appleTools == .ready ? issue?.code ?? "ready" : appleTools.code),
                "capturing": .bool(list.capturingDeviceIDs.contains(device.udid)),
                "capture_interface_id": .string(PacketSourceDevice.captureIdentifier(udid: device.udid)),
            ]
            if let message = appleTools.message ?? issue?.message(for: device) {
                value["message"] = .string(message)
            }
            return .object(value)
        }
        let androids = (list.android?.devices ?? []).map { device -> TCPViewerMCPValue in
            let issue = AndroidDeviceIssue.issue(for: device)
            var value: [String: TCPViewerMCPValue] = [
                "id": .string(device.serial),
                "name": .string(device.name),
                "kind": .string("android"),
                "platform": .string("Android"),
                "os_version": device.osVersion.map(TCPViewerMCPValue.string) ?? .null,
                "model": device.model.map(TCPViewerMCPValue.string) ?? .null,
                "connection": .string(device.isEmulator ? "emulator" : device.isUSB ? "usb" : "wifi"),
                "status": .string(androidTools == .ready ? issue?.code ?? "ready" : androidTools.code),
                "capturing": .bool(list.capturingDeviceIDs.contains(device.serial)),
                "capture_interface_id": .string(device.interfaceID),
            ]
            if let message = androidTools.message ?? issue?.message(for: device) {
                value["message"] = .string(message)
            }
            return .object(value)
        }
        let devices = iPhones + androids
        return [
            "devices": .array(devices),
            "count": .int(devices.count),
            "apple_tools": toolsData(code: list.iOS.map { $0.tools.code } ?? "unknown", message: list.iOS?.tools.message),
            "android_tools": toolsData(code: list.android.map { $0.tools.code } ?? "unknown", message: list.android?.tools.message),
        ]
    }

    private static func toolsData(code: String, message: String?) -> TCPViewerMCPValue {
        var value: [String: TCPViewerMCPValue] = ["status": .string(code)]
        if let message { value["message"] = .string(message) }
        return .object(value)
    }
}
