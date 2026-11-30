//
//  DeviceCaptureInterface.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// Interface IDs of captures from a plugged-in device rather than this Mac: an iPhone's rvi interface
/// (`rvi0`) or an Android device's adb stream (`adb:<serial>`).
enum DeviceCaptureInterface {
    static func isDevice(_ interfaceID: String) -> Bool {
        interfaceID.hasPrefix("rvi") || interfaceID.hasPrefix(AndroidDevice.interfaceIDPrefix)
    }

    /// What a device's row and Device column show until its own name is known.
    static func placeholderName(_ interfaceID: String) -> String {
        guard interfaceID.hasPrefix(AndroidDevice.interfaceIDPrefix) else { return "iPhone or iPad (\(interfaceID))" }
        return "Android (\(interfaceID.dropFirst(AndroidDevice.interfaceIDPrefix.count)))"
    }
}

extension PacketSourceDevice {
    /// A USB iPhone or iPad as the sidebar names it.
    init(_ device: IOSDevice) {
        self.init(id: device.udid, name: device.name, kind: device.isIPad ? .iPad : .iPhone)
    }

    /// An Android device or emulator as the sidebar names it.
    init(_ device: AndroidDevice) {
        self.init(id: device.serial, name: device.name, kind: .android)
    }
}
