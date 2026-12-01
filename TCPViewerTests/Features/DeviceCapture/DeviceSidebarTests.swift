//
//  DeviceSidebarTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import PcapPlusPlusCore
import Testing
@testable import TCPViewer

/// Each USB device gets its own row under Devices, with its Apps and Domains; All keeps every device and this Mac.
struct DeviceSidebarTests {
    private static let phone = PacketSourceDevice(id: "UDID-PHONE", name: "Ironman", kind: .iPhone)
    private static let tablet = PacketSourceDevice(id: "UDID-PAD", name: "Studio iPad", kind: .iPad)
    private static let pixel = PacketSourceDevice(id: "emulator-5554", name: "Pixel 10 Pro 2", kind: .android)

    @Test func pluggedInDeviceShowsByNameBeforeAnyTraffic() throws {
        let service = PacketSourceListService()
        service.updatePluggedDevices([Self.phone])

        let devices = try #require(service.snapshot(for: .empty).roots.first { $0.id == PacketSourceListTreeBuilder.devicesGroupID })
        #expect(devices.children.map(\.title) == ["Add Device", "Ironman"])
        // Add Device leads the group and opens the connection guide; it isn't a device itself.
        let addDevice = devices.children[0]
        #expect(addDevice.systemImageName == "plus.circle")
        #expect(addDevice.workspaceMode == .device)
        #expect(addDevice.device == nil)
        let row = devices.children[1]
        #expect(row.device == Self.phone)
        #expect(row.selection == nil)
        #expect(row.workspaceMode == .device)
        #expect(row.systemImageName == "iphone")
        #expect(row.children.isEmpty)
    }

    @Test func eachDeviceGroupsItsOwnAppsAndDomainsAndAllKeepsEverything() throws {
        let service = PacketSourceListService()
        service.updatePluggedDevices([Self.phone, Self.tablet])
        service.rememberDevice(Self.phone, interfaceID: "rvi0")
        service.rememberDevice(Self.tablet, interfaceID: "rvi1")
        var state = PacketIngestState.empty
        state.append([
            packet(1, interface: "rvi0", app: "Zalo", domain: "log.api.zaloapp.com"),
            packet(2, interface: "rvi0", app: "Zalo", domain: "log.api.zaloapp.com"),
            packet(3, interface: "rvi1", app: "Weather", domain: "weather.example.com"),
            packet(4, interface: "en0", app: "Safari", domain: "apple.com"),
        ], source: .live)

        let snapshot = service.snapshot(for: state)
        let devices = try #require(snapshot.roots.first { $0.id == PacketSourceListTreeBuilder.devicesGroupID })
        let phoneRow = try #require(devices.children.first { $0.title == "Ironman" })
        #expect(phoneRow.count == 2)
        #expect(phoneRow.selection == .device("rvi0", .allPackets))
        // Still plugged in, so its menu can stop or restart the capture; its Apps and Domains rows can't.
        #expect(phoneRow.device == Self.phone)
        #expect(phoneRow.children.allSatisfy { $0.device == nil })
        #expect(phoneRow.children.map(\.title) == ["Apps", "Domains"])
        #expect(phoneRow.children[0].children.map(\.title) == ["Zalo"])
        #expect(phoneRow.children[0].children[0].children.map(\.title) == ["log.api.zaloapp.com"])
        #expect(phoneRow.children[1].children.map(\.title) == ["log.api.zaloapp.com"])

        // A second device has its own row with only its traffic.
        let tabletRow = try #require(devices.children.first { $0.title == "Studio iPad" })
        #expect(tabletRow.systemImageName == "ipad")
        #expect(tabletRow.children[0].children.map(\.title) == ["Weather"])

        // All is everything: both devices and this Mac.
        let apps = try #require(snapshot.item(for: .apps))
        #expect(Set(apps.children.map(\.title)) == ["Zalo", "Weather", "Safari"])
        #expect(snapshot.contains(selection: .device("rvi1", .domain(PacketSourceDomainKey(rawValue: "weather.example.com", isMissingDomain: false)))))
    }

    // The interface menu's Devices group lists what's plugged in now, with or without traffic, in sidebar order.
    @Test func pluggedDevicesListOnlyDevicesPluggedInNow() {
        let service = PacketSourceListService()
        service.updatePluggedDevices([Self.pixel, Self.phone])
        service.rememberDevice(Self.tablet, interfaceID: "rvi1")
        var state = PacketIngestState.empty
        state.append([packet(1, interface: "rvi1", app: "Weather", domain: "weather.example.com")], source: .live)

        let snapshot = service.snapshot(for: state)
        #expect(snapshot.pluggedDevices == [Self.pixel, Self.phone])
        #expect(PacketSourceListSnapshot.empty.pluggedDevices.isEmpty)
        // The device chosen for Start resolves only while it's plugged in.
        #expect(snapshot.pluggedDevice(withID: Self.pixel.id) == Self.pixel)
        #expect(snapshot.pluggedDevice(withID: Self.tablet.id) == nil)
        #expect(snapshot.pluggedDevice(withID: nil) == nil)
    }

    @Test func unpluggedDeviceKeepsItsTrafficAndName() throws {
        let service = PacketSourceListService()
        service.updatePluggedDevices([Self.phone])
        service.rememberDevice(Self.phone, interfaceID: "rvi0")
        var state = PacketIngestState.empty
        state.append([packet(1, interface: "rvi0", app: "Zalo", domain: "log.api.zaloapp.com")], source: .live)
        _ = service.snapshot(for: state)

        service.updatePluggedDevices([])
        let devices = try #require(service.snapshot(for: state).roots.first { $0.id == PacketSourceListTreeBuilder.devicesGroupID })
        #expect(devices.children.map(\.title) == ["Add Device", "Ironman"])
        #expect(devices.children[1].count == 1)
        // Unplugged, there's nothing left to capture: its row only narrows the packets.
        #expect(devices.children[1].device == nil)
    }

    // The menu starts or stops a capture and copies the device's name and the identifier its tools use.
    @Test func deviceMenuNamesItsActionsByDeviceAndCaptureState() {
        let idle = PacketSourceListDeviceMenu(device: Self.phone, isCapturing: false)
        #expect(idle.captureTitle == "Start Capture")
        #expect(idle.copyActions == [
            PacketSourceListCopyAction(menuTitle: "Copy Device Name", value: "Ironman"),
            PacketSourceListCopyAction(menuTitle: "Copy UDID", value: "UDID-PHONE"),
        ])

        let capturing = PacketSourceListDeviceMenu(device: Self.pixel, isCapturing: true)
        #expect(capturing.captureTitle == "Stop Capture")
        #expect(capturing.copyActions.map(\.menuTitle) == ["Copy Device Name", "Copy Serial Number"])
        #expect(capturing.copyActions.last?.value == "emulator-5554")
    }

    @Test func deviceSelectionsMatchOnlyThatDevicesPackets() {
        let zalo = PacketSourceListClassifier.clientIdentity(for: packet(1, interface: "rvi0", app: "Zalo", domain: nil))!.key
        let phonePacket = packet(1, interface: "rvi0", app: "Zalo", domain: "log.api.zaloapp.com")
        let tabletPacket = packet(2, interface: "rvi1", app: "Zalo", domain: "log.api.zaloapp.com")
        let macPacket = packet(3, interface: "en0", app: "Zalo", domain: "log.api.zaloapp.com")

        let selection = PacketSourceListSelection.device("rvi0", .app(zalo))
        #expect(PacketSourceListPacketMatcher.matches(phonePacket, selection: selection, pinnedItems: []))
        #expect(!PacketSourceListPacketMatcher.matches(tabletPacket, selection: selection, pinnedItems: []))
        #expect(!PacketSourceListPacketMatcher.matches(macPacket, selection: selection, pinnedItems: []))
        #expect(PacketSourceListPacketMatcher.matches(macPacket, selection: .app(zalo), pinnedItems: []))
    }

    // The Device column says where a packet came from; the table swaps in the device's name from its sidebar row.
    @Test func deviceColumnTellsTheMacAndDevicesApart() {
        let mac = PacketTableRow(packet: packet(1, interface: "en0", app: "Safari", domain: nil))
        let phone = PacketTableRow(packet: packet(2, interface: "rvi0", app: "Zalo", domain: nil))
        #expect(mac.text(for: .device) == "This Mac")
        #expect(mac.deviceInterfaceID == nil)
        #expect(phone.text(for: .device) == "iPhone or iPad (rvi0)")
        #expect(phone.deviceInterfaceID == "rvi0")
        #expect(PacketTableColumnService().definition(identifier: "device")?.isDefaultVisible == false)
    }

    // rvictl reuses rvi0 for the next device, so packets are keyed per device, still recognised as device traffic.
    @Test func captureIdentifiersAreOnePerDevice() {
        #expect(Self.phone.captureIdentifier != Self.tablet.captureIdentifier)
        #expect(Self.phone.captureIdentifier == PacketSourceDevice.captureIdentifier(udid: Self.phone.id))
        let packet = packet(1, interface: Self.phone.captureIdentifier, app: "Zalo", domain: nil)
        #expect(PacketSourceListClassifier.deviceInterfaceID(for: packet) == Self.phone.captureIdentifier)
    }

    // Capturing a device needs a live tab; a tab showing a saved file says so instead of pretending to start.
    @Test func capturingADeviceInAFileTabExplainsWhy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = UserDefaults(suiteName: "DeviceSidebarTests.\(UUID().uuidString)")!
        let workspace = TCPViewerCaptureWorkspace(
            services: .foundation,
            kind: .offline,
            userDefaults: defaults,
            pinService: PacketPinService(storageURL: directory.appendingPathComponent("Pins.json")),
            savedPacketService: SavedPacketService(storageURL: directory.appendingPathComponent("Saved.json")),
            customFilterService: PacketCustomFilterService(storageURL: directory.appendingPathComponent("Filters.json"))
        )
        let viewModel = NetworkInspectorViewModel(services: .foundation, captureWorkspace: workspace, userDefaults: defaults)
        var received: TCPViewerCoreError?
        viewModel.captureDevice(interfaceName: "rvi0", device: Self.phone) { received = $0 }

        let error = try #require(received)
        #expect(error.message.contains("saved capture"))
        viewModel.close()
    }

    // An Android device's adb stream groups its traffic like an iPhone's rvi interface, next to it.
    @Test func androidDeviceGetsItsOwnRowAndDeviceColumn() throws {
        let service = PacketSourceListService()
        service.updatePluggedDevices([Self.phone, Self.pixel])
        #expect(Self.pixel.captureIdentifier == "adb:emulator-5554")
        service.rememberDevice(Self.pixel, interfaceID: Self.pixel.captureIdentifier)
        var state = PacketIngestState.empty
        state.append([
            packet(1, interface: "adb:emulator-5554", app: nil, domain: "android.googleapis.com"),
            packet(2, interface: "en0", app: "Safari", domain: "apple.com"),
        ], source: .live)

        let devices = try #require(service.snapshot(for: state).roots.first { $0.id == PacketSourceListTreeBuilder.devicesGroupID })
        let pixelRow = try #require(devices.children.first { $0.title == "Pixel 10 Pro 2" })
        #expect(pixelRow.systemImageName == "smartphone")
        #expect(pixelRow.count == 1)
        #expect(pixelRow.selection == .device("adb:emulator-5554", .allPackets))
        #expect(pixelRow.children.last?.children.map(\.title) == ["android.googleapis.com"])

        let row = PacketTableRow(packet: packet(1, interface: "adb:emulator-5554", app: nil, domain: nil))
        #expect(row.deviceInterfaceID == "adb:emulator-5554")
        #expect(row.text(for: .device) == "Android (emulator-5554)")
    }

    @Test func onlyDeviceInterfacesCountAsDevices() {
        #expect(DeviceCaptureInterface.isDevice("rvi0"))
        #expect(DeviceCaptureInterface.isDevice(Self.phone.captureIdentifier))
        #expect(DeviceCaptureInterface.isDevice("adb:R58M123ABC"))
        #expect(!DeviceCaptureInterface.isDevice("en0"))
        #expect(!DeviceCaptureInterface.isDevice("bridge100"))
    }

    @Test func sessionFilesKeepDeviceSelections() {
        let domain = PacketSourceDomainKey(rawValue: "log.api.zaloapp.com", isMissingDomain: false)
        for selection: PacketSourceListSelection in [.device("rvi0", .allPackets), .device("rvi1", .appDomain(PacketSourceClientKey(rawValue: "name:Zalo"), domain))] {
            #expect(TCPViewSessionSourceListSelectionRecord(selection: selection).selection() == selection)
        }
    }

    private func packet(_ number: UInt64, interface: String, app: String?, domain: String?) -> PacketSummary {
        PacketSummary(
            packetNumber: number,
            timestamp: Date(timeIntervalSince1970: TimeInterval(number)),
            source: .live,
            interfaceID: interface,
            transportHint: .tcp,
            endpoints: PacketEndpoints(
                source: PacketEndpoint(address: "192.168.0.58", port: 50_000),
                destination: PacketEndpoint(address: "49.213.114.49", port: 443)
            ),
            originalLength: 128,
            capturedLength: 128,
            infoSummary: "Packet \(number)",
            layers: [],
            decodeStatus: PacketDecodeStatus(kind: .complete),
            captureMetadata: PacketCaptureMetadata(linkType: .ethernet, isTruncated: false),
            sniDomainName: domain,
            client: app.map { PacketClient(pid: 10, name: $0, displayName: $0) }
        )
    }
}
