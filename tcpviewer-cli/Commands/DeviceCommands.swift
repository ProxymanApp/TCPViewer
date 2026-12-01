//
//  DeviceCommands.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import ArgumentParser
import Foundation

struct DevicesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices",
        abstract: "List and capture iPhones, iPads, and Android devices connected to this Mac.",
        subcommands: [DevicesListCommand.self, DevicesStartCommand.self, DevicesStopCommand.self]
    )
}

struct DevicesListCommand: ParsableCommand, TCPViewerCLIRequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List connected devices and whether each can be captured now."
    )
    @OptionGroup var global: TCPViewerCLIGlobalOptions

    func run() throws {
        try execute(.devicesList)
    }
}

struct DevicesStartCommand: ParsableCommand, TCPViewerCLIRequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Capture a connected device alongside this Mac, starting this Mac's capture first when idle."
    )
    @OptionGroup var global: TCPViewerCLIGlobalOptions

    @Argument(help: "Device ID from devices list: an iPhone or iPad UDID, or an adb serial.")
    var deviceID: String

    func validate() throws {
        try DeviceIDValidation.validate(deviceID)
    }

    // Allow for this Mac's capture starting plus the device's own start (rvictl, or adb and root).
    func run() throws {
        try execute(.devicesStart, params: ["device_id": .string(deviceID)], defaultTimeout: 60)
    }
}

struct DevicesStopCommand: ParsableCommand, TCPViewerCLIRequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop capturing one device; this Mac and other devices keep capturing."
    )
    @OptionGroup var global: TCPViewerCLIGlobalOptions

    @Argument(help: "Device ID from devices list.")
    var deviceID: String

    func validate() throws {
        try DeviceIDValidation.validate(deviceID)
    }

    func run() throws {
        try execute(.devicesStop, params: ["device_id": .string(deviceID)])
    }
}

private enum DeviceIDValidation {
    // UDIDs and adb serials are short printable strings; reject anything else before contacting the app.
    static func validate(_ deviceID: String) throws {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ValidationError("DEVICE_ID must contain between 1 and 256 printable UTF-8 bytes.")
        }
    }
}
