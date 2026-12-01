//
//  PacketSourceListService.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 25/4/26.
//

import Foundation
import PcapPlusPlusCore

struct PacketSourceClientKey: Hashable, Sendable {
    let rawValue: String
}

struct PacketSourceDomainKey: Hashable, Sendable {
    let rawValue: String
    let isMissingDomain: Bool

    static let ipAddresses = PacketSourceDomainKey(rawValue: "ip-addresses", isMissingDomain: true)
}

struct PacketSourceIPAddressKey: Hashable, Sendable {
    let rawValue: String
}

enum PacketSourceListSelection: Hashable, Sendable {
    case allPackets
    case pinned
    case pinnedItem(PacketPinID)
    case pinnedItemDomain(PacketPinID, PacketSourceDomainKey)
    case pinnedItemIPAddress(PacketPinID, PacketSourceIPAddressKey)
    case saved
    case files
    case file(ImportedCaptureFileID)
    case fileApps(ImportedCaptureFileID)
    case fileApp(ImportedCaptureFileID, PacketSourceClientKey)
    case fileAppDomain(ImportedCaptureFileID, PacketSourceClientKey, PacketSourceDomainKey)
    case fileAppIPAddress(ImportedCaptureFileID, PacketSourceClientKey, PacketSourceIPAddressKey)
    case fileDomains(ImportedCaptureFileID)
    case fileDomain(ImportedCaptureFileID, PacketSourceDomainKey)
    case fileIPAddress(ImportedCaptureFileID, PacketSourceIPAddressKey)
    case apps
    case app(PacketSourceClientKey)
    case appDomain(PacketSourceClientKey, PacketSourceDomainKey)
    case appIPAddress(PacketSourceClientKey, PacketSourceIPAddressKey)
    case domains
    case domain(PacketSourceDomainKey)
    case ipAddress(PacketSourceIPAddressKey)
    /// A USB iPhone or iPad's packets, by the rvi interface they were captured on, narrowed by an unscoped selection.
    indirect case device(String, PacketSourceListSelection)

    var isImportedFileSelection: Bool {
        switch self {
        case .file, .fileApps, .fileApp, .fileAppDomain, .fileAppIPAddress, .fileDomains, .fileDomain, .fileIPAddress:
            return true
        case .allPackets, .pinned, .pinnedItem, .pinnedItemDomain, .pinnedItemIPAddress,
                .saved, .files, .apps, .app, .appDomain, .appIPAddress, .domains, .domain, .ipAddress, .device:
            return false
        }
    }
}

/// A plugged-in device as the sidebar names it: a USB iPhone or iPad, or an Android device or emulator.
struct PacketSourceDevice: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case iPhone, iPad, android

        var systemImageName: String {
            switch self {
            case .iPhone: "iphone"
            case .iPad: "ipad"
            case .android: "smartphone"
            }
        }
    }

    /// The iPhone's UDID or the Android device's adb serial.
    let id: String
    let name: String
    let kind: Kind

    /// The interface ID this device's packets are recorded under. rvictl hands the next device the same rvi0
    /// once the last one stops, so an iPhone's packets are keyed by device, not by interface name; an Android
    /// device's adb stream is already its own (`adb:<serial>`).
    var captureIdentifier: String {
        kind == .android ? AndroidDevice.interfaceID(serial: id) : Self.captureIdentifier(udid: id)
    }

    static func captureIdentifier(udid: String) -> String { "rvi@\(udid)" }
}

enum PacketSourceListItemKind: Hashable, Sendable {
    case group
    case favorite
    case folder
    case app
    case domain
    case pin
}

struct PacketSourceListItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let systemImageName: String?
    let iconFilePath: String?
    let count: Int?
    let kind: PacketSourceListItemKind
    let selection: PacketSourceListSelection?
    let workspaceMode: NetworkInspectorWorkspaceMode?
    /// Set on a plugged-in device's row: its menu starts or stops capturing it, and before it has traffic
    /// (no `selection`) selecting the row opens that device's Device page.
    let device: PacketSourceDevice?
    let children: [PacketSourceListItem]

    init(
        id: String,
        title: String,
        systemImageName: String?,
        iconFilePath: String?,
        count: Int?,
        kind: PacketSourceListItemKind,
        selection: PacketSourceListSelection?,
        workspaceMode: NetworkInspectorWorkspaceMode? = nil,
        device: PacketSourceDevice? = nil,
        children: [PacketSourceListItem]
    ) {
        self.id = id
        self.title = title
        self.systemImageName = systemImageName
        self.iconFilePath = iconFilePath
        self.count = count
        self.kind = kind
        self.selection = selection
        self.workspaceMode = workspaceMode
        self.device = device
        self.children = children
    }

    var isGroup: Bool {
        kind == .group
    }

    var isNavigable: Bool {
        selection != nil || workspaceMode != nil
    }

    var countText: String? {
        guard let count, count > 0 else {
            return nil
        }

        return "\(count)"
    }
}

struct PacketSourceListSnapshot: Equatable, Sendable {
    let roots: [PacketSourceListItem]

    static let empty = PacketSourceListSnapshot(
        roots: PacketSourceListTreeBuilder.makeRoots(
            appBuckets: [],
            domainBuckets: [],
            ipAddressBuckets: [],
            importedFileBuckets: [],
            pinnedBuckets: [],
            savedPacketCount: 0
        )
    )

    // Return a display-only filtered tree while preserving ancestors for matching children.
    func filtered(matching filterText: String) -> PacketSourceListSnapshot {
        let normalizedFilter = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedFilter.isEmpty else {
            return self
        }

        return PacketSourceListSnapshot(roots: roots.compactMap { item in
            Self.filtered(item: item, matching: normalizedFilter)
        })
    }

    /// Captured devices' names by rvi interface; looks only at the Devices group, so it's cheap on every render.
    var deviceNamesByInterface: [String: String] {
        guard let devices = roots.first(where: { $0.id == PacketSourceListTreeBuilder.devicesGroupID }) else { return [:] }
        var names: [String: String] = [:]
        for row in devices.children {
            if case .device(let interfaceID, .allPackets) = row.selection {
                names[interfaceID] = row.title
            }
        }
        return names
    }

    /// Plugged-in devices in sidebar order, for the interface menu's Devices submenu; looks only at the Devices group.
    var pluggedDevices: [PacketSourceDevice] {
        roots.first { $0.id == PacketSourceListTreeBuilder.devicesGroupID }?.children.compactMap(\.device) ?? []
    }

    /// The plugged-in device with this UDID or serial; nil once it's unplugged.
    func pluggedDevice(withID id: String?) -> PacketSourceDevice? {
        guard let id else { return nil }
        return pluggedDevices.first { $0.id == id }
    }

    func contains(selection: PacketSourceListSelection) -> Bool {
        if selection == .allPackets {
            return true
        }

        return item(for: selection) != nil
    }

    func item(for selection: PacketSourceListSelection) -> PacketSourceListItem? {
        firstItem { $0.selection == selection }
    }

    func firstItem(where matches: (PacketSourceListItem) -> Bool) -> PacketSourceListItem? {
        for root in roots {
            if let item = root.firstItem(where: matches) {
                return item
            }
        }

        return nil
    }

    private static func filtered(item: PacketSourceListItem, matching filterText: String) -> PacketSourceListItem? {
        // Capture and Device navigation stay available while the text field filters packet sources.
        if item.id == PacketSourceListTreeBuilder.captureGroupID || item.id == PacketSourceListTreeBuilder.devicesGroupID {
            return item
        }
        if item.title.localizedCaseInsensitiveContains(filterText) {
            return item
        }

        let filteredChildren = item.children.compactMap { child in
            filtered(item: child, matching: filterText)
        }
        guard !filteredChildren.isEmpty else {
            return nil
        }

        return PacketSourceListItem(
            id: item.id,
            title: item.title,
            systemImageName: item.systemImageName,
            iconFilePath: item.iconFilePath,
            count: item.count,
            kind: item.kind,
            selection: item.selection,
            workspaceMode: item.workspaceMode,
            device: item.device,
            children: filteredChildren
        )
    }
}

extension PacketSourceListItem {
    func firstItem(where matches: (PacketSourceListItem) -> Bool) -> PacketSourceListItem? {
        if matches(self) {
            return self
        }

        for child in children {
            if let item = child.firstItem(where: matches) {
                return item
            }
        }

        return nil
    }
}

struct PacketSourceClientIdentity: Hashable, Sendable {
    let key: PacketSourceClientKey
    let displayName: String
    let iconFilePath: String?
}

struct PacketSourceDomainIdentity: Hashable, Sendable {
    let key: PacketSourceDomainKey
    let displayName: String
}

struct PacketSourceIPAddressIdentity: Hashable, Sendable {
    let key: PacketSourceIPAddressKey
    let displayName: String
}

enum PacketSourceListPinTarget: Hashable, Sendable {
    case client(PacketSourceClientIdentity)
    case domain(PacketSourceDomainIdentity)
}

enum PacketSourceListDeletionAction: Equatable, Sendable {
    case none
    case deletePin(PacketPinID)
    case deletePackets(PacketSourceListSelection)

    var isEnabled: Bool {
        self != .none
    }
}

struct PacketSourceListCopyAction: Equatable, Sendable {
    let menuTitle: String
    let value: String
}

enum PacketSourceListCopyPolicy {
    static func action(for item: PacketSourceListItem?) -> PacketSourceListCopyAction? {
        guard let item,
              let value = trimmed(item.title),
              let selection = item.selection else {
            return nil
        }
        if case .device(_, let scoped) = selection {
            return action(for: PacketSourceListItem(
                id: item.id, title: item.title, systemImageName: nil, iconFilePath: nil, count: item.count,
                kind: item.kind, selection: scoped, children: []
            ))
        }

        // Limit copying to concrete app/domain/IP rows so group placeholders are not mislabeled.
        switch selection {
        case .app, .fileApp:
            return PacketSourceListCopyAction(menuTitle: "Copy App Name", value: value)
        case .pinnedItem(let pinID) where pinID.rawValue.hasPrefix("client:"):
            return PacketSourceListCopyAction(menuTitle: "Copy App Name", value: value)
        case .pinnedItem(let pinID) where pinID.rawValue.hasPrefix("domain:"):
            return PacketSourceListCopyAction(menuTitle: "Copy Domain Name", value: value)
        case .pinnedItem(let pinID) where pinID.rawValue.hasPrefix("ip:"):
            return PacketSourceListCopyAction(menuTitle: "Copy IP Address", value: value)
        case .appDomain(_, let key),
                .domain(let key),
                .fileAppDomain(_, _, let key),
                .fileDomain(_, let key),
                .pinnedItemDomain(_, let key):
            guard !key.isMissingDomain else {
                return nil
            }
            return PacketSourceListCopyAction(menuTitle: "Copy Domain Name", value: value)
        case .appIPAddress,
                .fileAppIPAddress,
                .fileIPAddress,
                .pinnedItemIPAddress,
                .ipAddress:
            return PacketSourceListCopyAction(menuTitle: "Copy IP Address", value: value)
        default:
            return nil
        }
    }

    private static func trimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// A plugged-in device's own actions at the top of its sidebar row's menu.
struct PacketSourceListDeviceMenu: Equatable {
    let device: PacketSourceDevice
    /// This tab captures the device now, so the menu stops it instead of starting it.
    let isCapturing: Bool

    var captureTitle: String { isCapturing ? "Stop Capture" : "Start Capture" }
    var captureSystemImageName: String { isCapturing ? "stop.circle" : "record.circle" }

    // The device's name, and the identifier Xcode (UDID) or adb (serial) knows it by.
    var copyActions: [PacketSourceListCopyAction] {
        [
            PacketSourceListCopyAction(menuTitle: "Copy Device Name", value: device.name),
            PacketSourceListCopyAction(menuTitle: device.kind == .android ? "Copy Serial Number" : "Copy UDID", value: device.id),
        ]
    }
}

enum PacketSourceListExportPolicy {
    static func selection(for item: PacketSourceListItem?) -> PacketSourceListSelection? {
        guard let item,
              let selection = item.selection,
              item.count ?? 0 > 0 else {
            return nil
        }

        switch selection {
        case .pinned, .pinnedItem, .pinnedItemDomain, .pinnedItemIPAddress,
                .files, .file, .fileApps, .fileApp, .fileAppDomain, .fileAppIPAddress, .fileDomains, .fileDomain, .fileIPAddress,
                .saved, .apps, .app, .appDomain, .appIPAddress, .domains, .domain, .ipAddress, .device:
            return selection
        case .allPackets:
            return nil
        }
    }
}

enum PacketSourceListFinderPolicy {
    // Reveal only app-backed rows with absolute local paths.
    static func fileURL(for item: PacketSourceListItem?) -> URL? {
        guard let item,
              let path = item.iconFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty,
              (path as NSString).isAbsolutePath else {
            return nil
        }

        switch item.kind {
        case .app, .pin:
            return URL(fileURLWithPath: path)
        case .group, .favorite, .folder, .domain:
            return nil
        }
    }
}

enum PacketSourceListPinPolicy {
    static func targets(for items: [PacketSourceListItem]) -> [PacketSourceListPinTarget] {
        var seenTargets = Set<PacketSourceListPinTarget>()
        var targets: [PacketSourceListPinTarget] = []

        for item in items {
            guard let target = target(for: item),
                  seenTargets.insert(target).inserted else {
                continue
            }
            targets.append(target)
        }

        return targets
    }

    static func target(for item: PacketSourceListItem?) -> PacketSourceListPinTarget? {
        guard let item else {
            return nil
        }

        switch item.selection {
        case .app(let key):
            return .client(PacketSourceClientIdentity(
                key: key,
                displayName: item.title,
                iconFilePath: item.iconFilePath
            ))
        case .appDomain(_, let key) where !key.isMissingDomain:
            return .domain(PacketSourceDomainIdentity(
                key: key,
                displayName: item.title
            ))
        case .domain(let key) where !key.isMissingDomain:
            return .domain(PacketSourceDomainIdentity(
                key: key,
                displayName: item.title
            ))
        default:
            return nil
        }
    }
}

enum PacketSourceListDeletionPolicy {
    static func action(for item: PacketSourceListItem?) -> PacketSourceListDeletionAction {
        guard let selection = item?.selection else {
            return .none
        }

        switch selection {
        case .pinnedItem(let pinID):
            return .deletePin(pinID)
        case .app, .appIPAddress, .pinnedItemIPAddress, .ipAddress:
            return .deletePackets(selection)
        case .appDomain(_, let key) where !key.isMissingDomain:
            return .deletePackets(selection)
        case .pinnedItemDomain(_, let key) where !key.isMissingDomain:
            return .deletePackets(selection)
        case .domain(let key) where !key.isMissingDomain:
            return .deletePackets(selection)
        default:
            return .none
        }
    }
}

enum PacketSourceListClassifier {
    static func clientIdentity(for packet: PacketSummary, iconFilePathOverride: String? = nil) -> PacketSourceClientIdentity? {
        guard let client = packet.client else {
            return nil
        }

        guard let identityValue = firstNonEmpty([
            client.bundleIdentifier,
            client.bundlePath,
            client.executablePath,
            client.displayName,
            client.name,
        ]) else {
            return nil
        }

        guard let displayName = firstNonEmpty([client.displayName, client.name, identityValue]) else {
            return nil
        }

        let keyPrefix: String
        if trimmed(client.bundleIdentifier) != nil {
            keyPrefix = "bundleIdentifier"
        } else if trimmed(client.bundlePath) != nil {
            keyPrefix = "bundlePath"
        } else if trimmed(client.executablePath) != nil {
            keyPrefix = "executablePath"
        } else if trimmed(client.displayName) != nil {
            keyPrefix = "displayName"
        } else {
            keyPrefix = "name"
        }

        return PacketSourceClientIdentity(
            key: PacketSourceClientKey(rawValue: "\(keyPrefix):\(identityValue)"),
            displayName: displayName,
            iconFilePath: iconFilePathOverride ?? PacketClientIconPathResolver.iconFilePath(for: client)
        )
    }

    static func domainIdentity(for packet: PacketSummary) -> PacketSourceDomainIdentity {
        guard let domainName = canonicalDomainName(packet.domainName) else {
            return PacketSourceDomainIdentity(key: .ipAddresses, displayName: "IP Addresses")
        }

        return PacketSourceDomainIdentity(
            key: PacketSourceDomainKey(rawValue: domainName, isMissingDomain: false),
            displayName: domainName
        )
    }

    static func canonicalDomainName(_ value: String?) -> String? {
        let normalized = value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard let normalized, !normalized.isEmpty, normalized.utf8.count <= 253 else {
            return nil
        }
        return normalized
    }

    static func ipAddressIdentities(for packet: PacketSummary) -> [PacketSourceIPAddressIdentity] {
        guard domainIdentity(for: packet).key.isMissingDomain else {
            return []
        }

        var seenKeys = Set<PacketSourceIPAddressKey>()
        return [
            trimmed(packet.endpoints.destination.address),
            trimmed(packet.endpoints.source.address),
        ].compactMap { address in
            guard let address else {
                return nil
            }

            let key = PacketSourceIPAddressKey(rawValue: address.lowercased())
            guard seenKeys.insert(key).inserted else {
                return nil
            }

            return PacketSourceIPAddressIdentity(
                key: key,
                displayName: address
            )
        }
    }

    static func matches(_ packet: PacketSummary, selection: PacketSourceListSelection) -> Bool {
        switch selection {
        case .allPackets:
            return true
        case .pinned, .pinnedItem, .saved,
                .files, .file, .fileApps, .fileApp, .fileAppDomain, .fileAppIPAddress, .fileDomains, .fileDomain, .fileIPAddress:
            return false
        case .apps:
            return clientIdentity(for: packet) != nil
        case .app(let key):
            return clientIdentity(for: packet)?.key == key
        case .appDomain(let clientKey, let domainKey):
            return clientIdentity(for: packet)?.key == clientKey &&
                domainIdentity(for: packet).key == domainKey
        case .appIPAddress(let clientKey, let ipAddressKey):
            return clientIdentity(for: packet)?.key == clientKey &&
                ipAddressIdentities(for: packet).contains { $0.key == ipAddressKey }
        case .domains:
            return true
        case .domain(let key):
            return domainIdentity(for: packet).key == key
        case .ipAddress(let key):
            return ipAddressIdentities(for: packet).contains { $0.key == key }
        case .pinnedItemDomain, .pinnedItemIPAddress:
            return false
        case .device(let interfaceID, let scoped):
            return packet.interfaceID == interfaceID && matches(packet, selection: scoped)
        }
    }

    /// Packets captured from a device arrive on its own interface: an iPhone's rvi one, an Android device's adb stream.
    static func deviceInterfaceID(for packet: PacketSummary) -> String? {
        guard let interfaceID = packet.interfaceID, DeviceCaptureInterface.isDevice(interfaceID) else { return nil }
        return interfaceID
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        values.lazy.compactMap(trimmed).first
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        return trimmed
    }
}

enum PacketSourceListPacketMatcher {
    static func matches(
        _ packet: PacketSummary,
        selection: PacketSourceListSelection,
        pinnedItems: [PacketPin],
        ingestState: PacketIngestState? = nil
    ) -> Bool {
        switch selection {
        case .files:
            return ingestState?.importedPacketReference(for: packet.id) != nil
        case .file(let fileID):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID
        case .fileApps(let fileID):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .apps)
        case .fileApp(let fileID, let clientKey):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .app(clientKey))
        case .fileAppDomain(let fileID, let clientKey, let domainKey):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .appDomain(clientKey, domainKey))
        case .fileAppIPAddress(let fileID, let clientKey, let ipAddressKey):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .appIPAddress(clientKey, ipAddressKey))
        case .fileDomains(let fileID):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .domains)
        case .fileDomain(let fileID, let domainKey):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .domain(domainKey))
        case .fileIPAddress(let fileID, let ipAddressKey):
            return ingestState?.importedPacketReference(for: packet.id)?.fileID == fileID &&
                PacketSourceListClassifier.matches(packet, selection: .ipAddress(ipAddressKey))
        case .pinned:
            return pinnedItems.contains { PacketPinMatcher.matches(packet, pin: $0) }
        case .pinnedItem(let pinID):
            guard let pin = pinnedItems.first(where: { $0.id == pinID }) else {
                return false
            }
            return PacketPinMatcher.matches(packet, pin: pin)
        case .pinnedItemDomain(let pinID, let domainKey):
            guard let pin = pinnedItems.first(where: { $0.id == pinID }),
                  pin.kind == .client else {
                return false
            }
            return PacketPinMatcher.matches(packet, pin: pin) &&
                PacketSourceListClassifier.matches(packet, selection: .domain(domainKey))
        case .pinnedItemIPAddress(let pinID, let ipAddressKey):
            guard let pin = pinnedItems.first(where: { $0.id == pinID }),
                  pin.kind == .client else {
                return false
            }
            return PacketPinMatcher.matches(packet, pin: pin) &&
                PacketSourceListClassifier.matches(packet, selection: .ipAddress(ipAddressKey))
        case .saved:
            return true
        default:
            return PacketSourceListClassifier.matches(packet, selection: selection)
        }
    }
}

final class PacketSourceListService {
    fileprivate struct PacketBucketAssignment: Equatable {
        var fileID: ImportedCaptureFileID?
        var deviceInterfaceID: String?
        var appIdentity: PacketSourceClientIdentity?
        var domainIdentity: PacketSourceDomainIdentity
        var ipAddressIdentities: [PacketSourceIPAddressIdentity]
        var pinIPAddresses: Set<String>
    }

    private var packetRevision: UInt64?
    private var packetLineageRevision: UInt64?
    private var sourcePacketCount = 0
    private var cachedSnapshot = PacketSourceListSnapshot.empty
    private var appBuckets: [PacketSourceClientKey: PacketSourceListTreeBuilder.AppBucket] = [:]
    private var appOrder: [PacketSourceClientKey] = []
    private var retainedEmptyAppIdentities: [PacketSourceClientKey: PacketSourceClientIdentity] = [:]
    private var retainedEmptyAppOrder: [PacketSourceClientKey] = []
    private var domainBuckets: [PacketSourceDomainKey: PacketSourceListTreeBuilder.DomainBucket] = [:]
    private var domainOrder: [PacketSourceDomainKey] = []
    private var ipAddressBuckets: [PacketSourceIPAddressKey: PacketSourceListTreeBuilder.IPAddressBucket] = [:]
    private var ipAddressOrder: [PacketSourceIPAddressKey] = []
    private var importedFilesByID: [ImportedCaptureFileID: ImportedCaptureFile] = [:]
    private var importedFileBuckets: [ImportedCaptureFileID: PacketSourceListTreeBuilder.ImportedFileBucket] = [:]
    private var importedFileOrder: [ImportedCaptureFileID] = []
    private var deviceBuckets: [String: PacketSourceListTreeBuilder.DeviceBucket] = [:]
    private var deviceOrder: [String] = []
    /// USB devices plugged in now (from the device monitor) and the device behind each captured rvi interface.
    private var pluggedDevices: [PacketSourceDevice] = []
    private var devicesByInterface: [String: PacketSourceDevice] = [:]
    private var devicesRevision: UInt64 = 0
    private var snapshotDevicesRevision: UInt64?
    private var packetAssignmentsByID: [PacketSummary.ID: PacketBucketAssignment] = [:]
    private var pinnedItems: [PacketPin] = []
    private var pinnedPacketCountsByID: [PacketPinID: Int] = [:]
    private var savedPacketCount = 0

    func reset() {
        packetRevision = nil
        packetLineageRevision = nil
        sourcePacketCount = 0
        cachedSnapshot = .empty
        appBuckets.removeAll(keepingCapacity: false)
        appOrder.removeAll(keepingCapacity: false)
        retainedEmptyAppIdentities.removeAll(keepingCapacity: false)
        retainedEmptyAppOrder.removeAll(keepingCapacity: false)
        domainBuckets.removeAll(keepingCapacity: false)
        domainOrder.removeAll(keepingCapacity: false)
        ipAddressBuckets.removeAll(keepingCapacity: false)
        ipAddressOrder.removeAll(keepingCapacity: false)
        importedFilesByID.removeAll(keepingCapacity: false)
        importedFileBuckets.removeAll(keepingCapacity: false)
        importedFileOrder.removeAll(keepingCapacity: false)
        deviceBuckets.removeAll(keepingCapacity: false)
        deviceOrder.removeAll(keepingCapacity: false)
        packetAssignmentsByID.removeAll(keepingCapacity: false)
        pinnedItems = []
        pinnedPacketCountsByID.removeAll(keepingCapacity: false)
        savedPacketCount = 0
    }

    // Keep a cleared app visible so its tab can remain scoped to new packets from the same app.
    func retainEmptyApp(_ item: PacketSourceListItem?) {
        guard let item, case .app(let key) = item.selection else {
            return
        }
        retainedEmptyAppIdentities[key] = PacketSourceClientIdentity(
            key: key,
            displayName: item.title,
            iconFilePath: item.iconFilePath
        )
        if !retainedEmptyAppOrder.contains(key) {
            retainedEmptyAppOrder.append(key)
        }
    }

    @discardableResult
    func removeRetainedEmptyApp(for selection: PacketSourceListSelection) -> Bool {
        guard case .app(let key) = selection else {
            return false
        }
        guard retainedEmptyAppIdentities.removeValue(forKey: key) != nil else {
            return false
        }
        retainedEmptyAppOrder.removeAll { $0 == key }
        packetRevision = nil
        return true
    }

    /// The devices plugged in now; returns whether the sidebar changes.
    @discardableResult
    func updatePluggedDevices(_ devices: [PacketSourceDevice]) -> Bool {
        guard devices != pluggedDevices else { return false }
        pluggedDevices = devices
        devicesRevision &+= 1
        return true
    }

    /// Names the device captured on `interfaceID`, so its row keeps its name after it's unplugged.
    @discardableResult
    func rememberDevice(_ device: PacketSourceDevice, interfaceID: String) -> Bool {
        guard devicesByInterface[interfaceID] != device else { return false }
        devicesByInterface[interfaceID] = device
        devicesRevision &+= 1
        return true
    }

    #if DEBUG
    func debugMemorySnapshot() -> PacketSourceListDebugSnapshot {
        PacketSourceListDebugSnapshot(
            appBucketCount: appBuckets.count,
            domainBucketCount: domainBuckets.count
        )
    }
    #endif

    // Keep the tree in sync with packet mutations, using append when packet lineage is unchanged.
    func snapshot(
        for ingestState: PacketIngestState,
        pinnedItems: [PacketPin] = [],
        savedPacketCount: Int = 0
    ) -> PacketSourceListSnapshot {
        let didChangePinnedItems = self.pinnedItems != pinnedItems
        guard packetRevision != ingestState.packetRevision ||
                didChangePinnedItems ||
                self.savedPacketCount != savedPacketCount ||
                snapshotDevicesRevision != devicesRevision else {
            return cachedSnapshot
        }

        self.pinnedItems = pinnedItems
        self.savedPacketCount = savedPacketCount
        importedFilesByID = [:]
        for file in ingestState.importedFiles where importedFilesByID[file.id] == nil {
            importedFilesByID[file.id] = file
        }

        // Same packets, new device list or saved count: nothing needs bucketing again.
        if packetRevision == ingestState.packetRevision,
           packetLineageRevision == ingestState.packetLineageRevision,
           !didChangePinnedItems {
            return storeSnapshot(for: ingestState)
        }

        if packetLineageRevision == ingestState.packetLineageRevision,
           sourcePacketCount <= ingestState.packets.count {
            syncImportedFileBuckets(with: ingestState.importedFiles)
            if didChangePinnedItems {
                rebuildPinnedCountsFromAssignments()
            }
            switch ingestState.lastMutation {
            case .append:
                return appendSnapshot(from: ingestState)
            case .appendWithMetadataUpdates(_, let updatedPacketIDs):
                appendPackets(Array(ingestState.packets[sourcePacketCount...]), in: ingestState)
                applyMetadataUpdates(packetIDs: updatedPacketIDs, in: ingestState)
                return storeSnapshot(for: ingestState)
            case .metadataUpdate(let packetIDs):
                applyMetadataUpdates(packetIDs: packetIDs, in: ingestState)
                return storeSnapshot(for: ingestState)
            default:
                break
            }
        }

        return rebuildSnapshot(from: ingestState)
    }

    private func rebuildSnapshot(from ingestState: PacketIngestState) -> PacketSourceListSnapshot {
        appOrder = retainedEmptyAppOrder.filter { retainedEmptyAppIdentities[$0] != nil }
        appBuckets = Dictionary(uniqueKeysWithValues: appOrder.compactMap { key in
            retainedEmptyAppIdentities[key].map { (key, PacketSourceListTreeBuilder.AppBucket(identity: $0)) }
        })
        domainBuckets = [:]
        domainOrder = []
        ipAddressBuckets = [:]
        ipAddressOrder = []
        importedFileBuckets = [:]
        importedFileOrder = []
        deviceBuckets = [:]
        deviceOrder = []
        packetAssignmentsByID.removeAll(keepingCapacity: true)
        pinnedPacketCountsByID.removeAll(keepingCapacity: true)
        syncImportedFileBuckets(with: ingestState.importedFiles)
        appendPackets(ingestState.packets, in: ingestState)
        return storeSnapshot(for: ingestState)
    }

    private func appendSnapshot(from ingestState: PacketIngestState) -> PacketSourceListSnapshot {
        appendPackets(Array(ingestState.packets[sourcePacketCount...]), in: ingestState)
        return storeSnapshot(for: ingestState)
    }

    private func appendPackets(_ packets: [PacketSummary], in ingestState: PacketIngestState) {
        for packet in packets {
            let assignment = makeAssignment(for: packet, in: ingestState)
            increment(for: assignment)
            packetAssignmentsByID[packet.id] = assignment
        }
    }

    private func syncImportedFileBuckets(with importedFiles: [ImportedCaptureFile]) {
        // File metadata owns visibility so empty imports still appear in the Files section.
        let importedFileIDs = Set(importedFiles.map(\.id))
        importedFileOrder.removeAll { !importedFileIDs.contains($0) }
        importedFileBuckets = importedFileBuckets.filter { importedFileIDs.contains($0.key) }

        var orderedIDs = Set(importedFileOrder)
        for file in importedFiles {
            if importedFileBuckets[file.id] == nil {
                importedFileBuckets[file.id] = PacketSourceListTreeBuilder.ImportedFileBucket(file: file)
            } else {
                importedFileBuckets[file.id]?.file = file
            }
            if orderedIDs.insert(file.id).inserted {
                importedFileOrder.append(file.id)
            }
        }
    }

    private func makeAssignment(for packet: PacketSummary, in ingestState: PacketIngestState) -> PacketBucketAssignment {
        PacketBucketAssignment(
            fileID: ingestState.importedPacketReference(for: packet.id)?.fileID,
            deviceInterfaceID: PacketSourceListClassifier.deviceInterfaceID(for: packet),
            appIdentity: PacketSourceListClassifier.clientIdentity(
                for: packet,
                iconFilePathOverride: ingestState.tcpviewSessionClientIconFilePath(for: packet.client)
            ),
            domainIdentity: PacketSourceListClassifier.domainIdentity(for: packet),
            ipAddressIdentities: PacketSourceListClassifier.ipAddressIdentities(for: packet),
            pinIPAddresses: Self.pinIPAddresses(for: packet)
        )
    }

    // Apply only the assignments that actually changed for the affected packets. Each packet costs
    // a constant number of dictionary ops, regardless of total packet count.
    private func applyMetadataUpdates(packetIDs: [PacketSummary.ID], in ingestState: PacketIngestState) {
        for packetID in packetIDs {
            guard let updatedPacket = ingestState.packet(withID: packetID) else {
                continue
            }
            let newAssignment = makeAssignment(for: updatedPacket, in: ingestState)
            if let oldAssignment = packetAssignmentsByID[packetID] {
                guard oldAssignment != newAssignment else {
                    continue
                }
                decrement(for: oldAssignment)
            }
            increment(for: newAssignment)
            packetAssignmentsByID[packetID] = newAssignment
        }
    }

    private func increment(for assignment: PacketBucketAssignment) {
        if let fileID = assignment.fileID,
           let importedFile = importedFilesByID[fileID] {
            var fileBucket: PacketSourceListTreeBuilder.ImportedFileBucket
            if let existingBucket = importedFileBuckets[fileID] {
                fileBucket = existingBucket
            } else {
                importedFileOrder.append(fileID)
                fileBucket = PacketSourceListTreeBuilder.ImportedFileBucket(file: importedFile)
            }
            fileBucket.increment(
                appIdentity: assignment.appIdentity,
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
            importedFileBuckets[fileID] = fileBucket
        }

        if let interfaceID = assignment.deviceInterfaceID {
            if deviceBuckets[interfaceID] == nil {
                deviceOrder.append(interfaceID)
                deviceBuckets[interfaceID] = PacketSourceListTreeBuilder.DeviceBucket(interfaceID: interfaceID)
            }
            deviceBuckets[interfaceID]?.traffic.increment(
                appIdentity: assignment.appIdentity,
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
        }

        if let appIdentity = assignment.appIdentity {
            var appBucket: PacketSourceListTreeBuilder.AppBucket
            if let existingBucket = appBuckets[appIdentity.key] {
                appBucket = existingBucket
            } else {
                appOrder.append(appIdentity.key)
                appBucket = PacketSourceListTreeBuilder.AppBucket(identity: appIdentity)
            }
            appBucket.increment(
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
            appBuckets[appIdentity.key] = appBucket
        }

        let domainIdentity = assignment.domainIdentity
        if domainBuckets[domainIdentity.key] == nil {
            domainOrder.append(domainIdentity.key)
            domainBuckets[domainIdentity.key] = PacketSourceListTreeBuilder.DomainBucket(identity: domainIdentity)
        }
        domainBuckets[domainIdentity.key]?.packetCount += 1

        for ipAddressIdentity in assignment.ipAddressIdentities {
            if ipAddressBuckets[ipAddressIdentity.key] == nil {
                ipAddressOrder.append(ipAddressIdentity.key)
                ipAddressBuckets[ipAddressIdentity.key] = PacketSourceListTreeBuilder.IPAddressBucket(identity: ipAddressIdentity)
            }
            ipAddressBuckets[ipAddressIdentity.key]?.packetCount += 1
        }

        incrementPinnedCounts(for: assignment)
    }

    private func decrement(for assignment: PacketBucketAssignment) {
        if let fileID = assignment.fileID, var bucket = importedFileBuckets[fileID] {
            bucket.decrement(
                appIdentity: assignment.appIdentity,
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
            if bucket.packetCount <= 0 && importedFilesByID[fileID] == nil {
                importedFileBuckets.removeValue(forKey: fileID)
                importedFileOrder.removeAll { $0 == fileID }
            } else {
                importedFileBuckets[fileID] = bucket
            }
        }

        if let interfaceID = assignment.deviceInterfaceID, var bucket = deviceBuckets[interfaceID] {
            bucket.traffic.decrement(
                appIdentity: assignment.appIdentity,
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
            if bucket.traffic.packetCount <= 0 {
                deviceBuckets.removeValue(forKey: interfaceID)
                deviceOrder.removeAll { $0 == interfaceID }
            } else {
                deviceBuckets[interfaceID] = bucket
            }
        }

        if let appIdentity = assignment.appIdentity, var bucket = appBuckets[appIdentity.key] {
            bucket.decrement(
                domainIdentity: assignment.domainIdentity,
                ipAddressIdentities: assignment.ipAddressIdentities
            )
            if bucket.packetCount <= 0 {
                appBuckets.removeValue(forKey: appIdentity.key)
                appOrder.removeAll { $0 == appIdentity.key }
            } else {
                appBuckets[appIdentity.key] = bucket
            }
        }

        let domainKey = assignment.domainIdentity.key
        if var bucket = domainBuckets[domainKey] {
            bucket.packetCount -= 1
            if bucket.packetCount <= 0 {
                domainBuckets.removeValue(forKey: domainKey)
                domainOrder.removeAll { $0 == domainKey }
            } else {
                domainBuckets[domainKey] = bucket
            }
        }

        for ipAddressIdentity in assignment.ipAddressIdentities {
            let key = ipAddressIdentity.key
            if var bucket = ipAddressBuckets[key] {
                bucket.packetCount -= 1
                if bucket.packetCount <= 0 {
                    ipAddressBuckets.removeValue(forKey: key)
                    ipAddressOrder.removeAll { $0 == key }
                } else {
                    ipAddressBuckets[key] = bucket
                }
            }
        }

        decrementPinnedCounts(for: assignment)
    }

    // Plugged-in devices first (with their latest captured interface), then captured devices that have left.
    private func makeDeviceRows() -> [PacketSourceListTreeBuilder.DeviceRow] {
        var rows: [PacketSourceListTreeBuilder.DeviceRow] = []
        var shownInterfaces = Set<String>()
        for device in pluggedDevices {
            let interfaceID = deviceOrder.last { devicesByInterface[$0]?.id == device.id }
                ?? devicesByInterface.first { $0.value.id == device.id }?.key
            if let interfaceID { shownInterfaces.insert(interfaceID) }
            rows.append(PacketSourceListTreeBuilder.DeviceRow(
                id: device.id, name: device.name, kind: device.kind, isPluggedIn: true,
                interfaceID: interfaceID, traffic: interfaceID.flatMap { deviceBuckets[$0]?.traffic }
            ))
        }
        for interfaceID in deviceOrder where !shownInterfaces.contains(interfaceID) {
            let device = devicesByInterface[interfaceID]
            rows.append(PacketSourceListTreeBuilder.DeviceRow(
                id: "interface:\(interfaceID)", name: device?.name ?? DeviceCaptureInterface.placeholderName(interfaceID),
                kind: device?.kind ?? (interfaceID.hasPrefix(AndroidDevice.interfaceIDPrefix) ? .android : .iPhone),
                isPluggedIn: false, interfaceID: interfaceID, traffic: deviceBuckets[interfaceID]?.traffic
            ))
        }
        return rows
    }

    private func storeSnapshot(for ingestState: PacketIngestState) -> PacketSourceListSnapshot {
        packetRevision = ingestState.packetRevision
        packetLineageRevision = ingestState.packetLineageRevision
        sourcePacketCount = ingestState.packets.count
        snapshotDevicesRevision = devicesRevision
        cachedSnapshot = PacketSourceListTreeBuilder.makeSnapshot(
            appBuckets: appOrder.compactMap { appBuckets[$0] },
            domainBuckets: domainOrder.compactMap { domainBuckets[$0] },
            ipAddressBuckets: ipAddressOrder.compactMap { ipAddressBuckets[$0] },
            importedFileBuckets: importedFileOrder.compactMap { importedFileBuckets[$0] },
            devices: makeDeviceRows(),
            pinnedBuckets: pinnedItems.map { pin in
                let pinnedAppBucket = pin.clientKey.map { PacketSourceClientKey(rawValue: $0) }.flatMap { appBuckets[$0] }
                return PacketSourceListTreeBuilder.PinnedBucket(
                    pin: pin,
                    packetCount: pinnedPacketCountsByID[pin.id, default: 0],
                    domainBuckets: pinnedAppBucket?.orderedDomainBuckets ?? [],
                    ipAddressBuckets: pinnedAppBucket?.orderedIPAddressBuckets ?? []
                )
            },
            savedPacketCount: savedPacketCount
        )
        return cachedSnapshot
    }

    private func rebuildPinnedCountsFromAssignments() {
        pinnedPacketCountsByID.removeAll(keepingCapacity: true)
        for assignment in packetAssignmentsByID.values {
            incrementPinnedCounts(for: assignment)
        }
    }

    private func incrementPinnedCounts(for assignment: PacketBucketAssignment) {
        guard !pinnedItems.isEmpty else {
            return
        }

        for pin in pinnedItems where matches(assignment, pin: pin) {
            pinnedPacketCountsByID[pin.id, default: 0] += 1
        }
    }

    private func decrementPinnedCounts(for assignment: PacketBucketAssignment) {
        guard !pinnedItems.isEmpty else {
            return
        }

        for pin in pinnedItems where matches(assignment, pin: pin) {
            let updatedCount = pinnedPacketCountsByID[pin.id, default: 0] - 1
            if updatedCount > 0 {
                pinnedPacketCountsByID[pin.id] = updatedCount
            } else {
                pinnedPacketCountsByID.removeValue(forKey: pin.id)
            }
        }
    }

    private func matches(_ assignment: PacketBucketAssignment, pin: PacketPin) -> Bool {
        switch pin.kind {
        case .domain:
            return assignment.domainIdentity.key.rawValue == pin.domain
        case .ip:
            guard let ipAddress = pin.ipAddress?.lowercased() else {
                return false
            }
            return assignment.pinIPAddresses.contains(ipAddress)
        case .client:
            return assignment.appIdentity?.key.rawValue == pin.clientKey
        }
    }

    private static func pinIPAddresses(for packet: PacketSummary) -> Set<String> {
        [
            packet.endpoints.source.address,
            packet.endpoints.destination.address,
        ].reduce(into: Set<String>()) { result, address in
            guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !address.isEmpty else {
                return
            }
            result.insert(address.lowercased())
        }
    }
}

#if DEBUG
struct PacketSourceListDebugSnapshot: Equatable {
    let appBucketCount: Int
    let domainBucketCount: Int
}
#endif

enum PacketSourceListTreeBuilder {
    struct AppBucket: Equatable, Sendable {
        let identity: PacketSourceClientIdentity
        var packetCount = 0
        private var domainBuckets: [PacketSourceDomainKey: DomainBucket] = [:]
        private var domainOrder: [PacketSourceDomainKey] = []
        private var ipAddressBuckets: [PacketSourceIPAddressKey: IPAddressBucket] = [:]
        private var ipAddressOrder: [PacketSourceIPAddressKey] = []

        init(identity: PacketSourceClientIdentity) {
            self.identity = identity
        }

        var orderedDomainBuckets: [DomainBucket] {
            domainOrder.compactMap { domainBuckets[$0] }
        }

        var orderedIPAddressBuckets: [IPAddressBucket] {
            ipAddressOrder.compactMap { ipAddressBuckets[$0] }
        }

        mutating func increment(
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            packetCount += 1
            incrementDomain(domainIdentity)
            for ipAddressIdentity in ipAddressIdentities {
                incrementIPAddress(ipAddressIdentity)
            }
        }

        mutating func decrement(
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            packetCount -= 1
            decrementDomain(domainIdentity.key)
            for ipAddressIdentity in ipAddressIdentities {
                decrementIPAddress(ipAddressIdentity.key)
            }
        }

        private mutating func incrementDomain(_ identity: PacketSourceDomainIdentity) {
            if domainBuckets[identity.key] == nil {
                domainOrder.append(identity.key)
                domainBuckets[identity.key] = DomainBucket(identity: identity)
            }
            domainBuckets[identity.key]?.packetCount += 1
        }

        private mutating func decrementDomain(_ key: PacketSourceDomainKey) {
            guard var bucket = domainBuckets[key] else {
                return
            }
            bucket.packetCount -= 1
            if bucket.packetCount <= 0 {
                domainBuckets.removeValue(forKey: key)
                domainOrder.removeAll { $0 == key }
            } else {
                domainBuckets[key] = bucket
            }
        }

        private mutating func incrementIPAddress(_ identity: PacketSourceIPAddressIdentity) {
            if ipAddressBuckets[identity.key] == nil {
                ipAddressOrder.append(identity.key)
                ipAddressBuckets[identity.key] = IPAddressBucket(identity: identity)
            }
            ipAddressBuckets[identity.key]?.packetCount += 1
        }

        private mutating func decrementIPAddress(_ key: PacketSourceIPAddressKey) {
            guard var bucket = ipAddressBuckets[key] else {
                return
            }
            bucket.packetCount -= 1
            if bucket.packetCount <= 0 {
                ipAddressBuckets.removeValue(forKey: key)
                ipAddressOrder.removeAll { $0 == key }
            } else {
                ipAddressBuckets[key] = bucket
            }
        }
    }

    struct DomainBucket: Equatable, Sendable {
        let identity: PacketSourceDomainIdentity
        var packetCount = 0
    }

    struct IPAddressBucket: Equatable, Sendable {
        let identity: PacketSourceIPAddressIdentity
        var packetCount = 0
    }

    /// Counts per app, domain and IP address inside one scope: an imported file or a USB device.
    struct ScopedTrafficBucket: Equatable, Sendable {
        var packetCount = 0
        private var appBuckets: [PacketSourceClientKey: AppBucket] = [:]
        private var appOrder: [PacketSourceClientKey] = []
        private var domainBuckets: [PacketSourceDomainKey: DomainBucket] = [:]
        private var domainOrder: [PacketSourceDomainKey] = []
        private var ipAddressBuckets: [PacketSourceIPAddressKey: IPAddressBucket] = [:]
        private var ipAddressOrder: [PacketSourceIPAddressKey] = []

        var orderedAppBuckets: [AppBucket] {
            appOrder.compactMap { appBuckets[$0] }
        }

        var orderedDomainBuckets: [DomainBucket] {
            domainOrder.compactMap { domainBuckets[$0] }
        }

        var orderedIPAddressBuckets: [IPAddressBucket] {
            ipAddressOrder.compactMap { ipAddressBuckets[$0] }
        }

        mutating func increment(
            appIdentity: PacketSourceClientIdentity?,
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            packetCount += 1
            if let appIdentity {
                if appBuckets[appIdentity.key] == nil {
                    appOrder.append(appIdentity.key)
                    appBuckets[appIdentity.key] = AppBucket(identity: appIdentity)
                }
                appBuckets[appIdentity.key]?.increment(
                    domainIdentity: domainIdentity,
                    ipAddressIdentities: ipAddressIdentities
                )
            }
            incrementDomain(domainIdentity)
            for ipAddressIdentity in ipAddressIdentities {
                incrementIPAddress(ipAddressIdentity)
            }
        }

        mutating func decrement(
            appIdentity: PacketSourceClientIdentity?,
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            packetCount -= 1
            if let appIdentity, var bucket = appBuckets[appIdentity.key] {
                bucket.decrement(domainIdentity: domainIdentity, ipAddressIdentities: ipAddressIdentities)
                if bucket.packetCount <= 0 {
                    appBuckets.removeValue(forKey: appIdentity.key)
                    appOrder.removeAll { $0 == appIdentity.key }
                } else {
                    appBuckets[appIdentity.key] = bucket
                }
            }
            decrementDomain(domainIdentity.key)
            for ipAddressIdentity in ipAddressIdentities {
                decrementIPAddress(ipAddressIdentity.key)
            }
        }

        private mutating func incrementDomain(_ identity: PacketSourceDomainIdentity) {
            if domainBuckets[identity.key] == nil {
                domainOrder.append(identity.key)
                domainBuckets[identity.key] = DomainBucket(identity: identity)
            }
            domainBuckets[identity.key]?.packetCount += 1
        }

        private mutating func decrementDomain(_ key: PacketSourceDomainKey) {
            guard var bucket = domainBuckets[key] else {
                return
            }
            bucket.packetCount -= 1
            if bucket.packetCount <= 0 {
                domainBuckets.removeValue(forKey: key)
                domainOrder.removeAll { $0 == key }
            } else {
                domainBuckets[key] = bucket
            }
        }

        private mutating func incrementIPAddress(_ identity: PacketSourceIPAddressIdentity) {
            if ipAddressBuckets[identity.key] == nil {
                ipAddressOrder.append(identity.key)
                ipAddressBuckets[identity.key] = IPAddressBucket(identity: identity)
            }
            ipAddressBuckets[identity.key]?.packetCount += 1
        }

        private mutating func decrementIPAddress(_ key: PacketSourceIPAddressKey) {
            guard var bucket = ipAddressBuckets[key] else {
                return
            }
            bucket.packetCount -= 1
            if bucket.packetCount <= 0 {
                ipAddressBuckets.removeValue(forKey: key)
                ipAddressOrder.removeAll { $0 == key }
            } else {
                ipAddressBuckets[key] = bucket
            }
        }
    }

    struct ImportedFileBucket: Equatable, Sendable {
        var file: ImportedCaptureFile
        private(set) var traffic = ScopedTrafficBucket()

        init(file: ImportedCaptureFile) {
            self.file = file
        }

        var packetCount: Int { traffic.packetCount }
        var orderedAppBuckets: [AppBucket] { traffic.orderedAppBuckets }
        var orderedDomainBuckets: [DomainBucket] { traffic.orderedDomainBuckets }
        var orderedIPAddressBuckets: [IPAddressBucket] { traffic.orderedIPAddressBuckets }

        mutating func increment(
            appIdentity: PacketSourceClientIdentity?,
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            traffic.increment(appIdentity: appIdentity, domainIdentity: domainIdentity, ipAddressIdentities: ipAddressIdentities)
        }

        mutating func decrement(
            appIdentity: PacketSourceClientIdentity?,
            domainIdentity: PacketSourceDomainIdentity,
            ipAddressIdentities: [PacketSourceIPAddressIdentity]
        ) {
            traffic.decrement(appIdentity: appIdentity, domainIdentity: domainIdentity, ipAddressIdentities: ipAddressIdentities)
        }
    }

    /// One USB iPhone or iPad's traffic, by the rvi interface it was captured on.
    struct DeviceBucket: Equatable, Sendable {
        let interfaceID: String
        var traffic = ScopedTrafficBucket()
    }

    /// One row under Devices: a device that's plugged in, captured, or both.
    struct DeviceRow: Equatable, Sendable {
        /// The UDID or adb serial, or `interface:<id>` for a captured device that has left.
        let id: String
        let name: String
        let kind: PacketSourceDevice.Kind
        /// Plugged in now, so its menu can capture it; a device that left keeps only its traffic.
        let isPluggedIn: Bool
        let interfaceID: String?
        let traffic: ScopedTrafficBucket?
    }

    struct PinnedBucket: Equatable, Sendable {
        let pin: PacketPin
        var packetCount = 0
        var domainBuckets: [DomainBucket] = []
        var ipAddressBuckets: [IPAddressBucket] = []
    }

    static let favoritesGroupID = "group:favorites"
    static let captureGroupID = "group:capture"
    static let overviewItemID = "capture:overview"
    static let devicesGroupID = "group:devices"
    static let deviceItemID = "devices:device"
    static let filesGroupID = "group:files"
    static let allGroupID = "group:all"
    static let pinnedFolderID = "favorite:pinned"
    static let appsFolderID = "folder:apps"
    static let domainsFolderID = "folder:domains"

    static let defaultExpandedItemIDs: Set<String> = [
        captureGroupID,
        devicesGroupID,
        favoritesGroupID,
        filesGroupID,
        allGroupID,
        pinnedFolderID,
        appsFolderID,
        domainsFolderID,
    ]

    static func makeSnapshot(
        appBuckets: [AppBucket],
        domainBuckets: [DomainBucket],
        ipAddressBuckets: [IPAddressBucket] = [],
        importedFileBuckets: [ImportedFileBucket] = [],
        devices: [DeviceRow] = [],
        pinnedBuckets: [PinnedBucket] = [],
        savedPacketCount: Int = 0
    ) -> PacketSourceListSnapshot {
        PacketSourceListSnapshot(
            roots: makeRoots(
                appBuckets: appBuckets,
                domainBuckets: domainBuckets,
                ipAddressBuckets: ipAddressBuckets,
                importedFileBuckets: importedFileBuckets,
                devices: devices,
                pinnedBuckets: pinnedBuckets,
                savedPacketCount: savedPacketCount
            )
        )
    }

    static func makeRoots(
        appBuckets: [AppBucket],
        domainBuckets: [DomainBucket],
        ipAddressBuckets: [IPAddressBucket] = [],
        importedFileBuckets: [ImportedFileBucket] = [],
        devices: [DeviceRow] = [],
        pinnedBuckets: [PinnedBucket] = [],
        savedPacketCount: Int = 0
    ) -> [PacketSourceListItem] {
        let appItems = appBuckets.map { bucket in
            PacketSourceListItem(
                id: "app:\(bucket.identity.key.rawValue)",
                title: bucket.identity.displayName,
                systemImageName: "app",
                iconFilePath: bucket.identity.iconFilePath,
                count: bucket.packetCount,
                kind: .app,
                selection: .app(bucket.identity.key),
                children: makeDomainItems(
                    domainBuckets: bucket.orderedDomainBuckets,
                    ipAddressBuckets: bucket.orderedIPAddressBuckets,
                    idPrefix: "app:\(bucket.identity.key.rawValue)",
                    domainSelection: { .appDomain(bucket.identity.key, $0) },
                    ipAddressSelection: { .appIPAddress(bucket.identity.key, $0) }
                )
            )
        }
        let domainItems = makeDomainItems(
            domainBuckets: domainBuckets,
            ipAddressBuckets: ipAddressBuckets,
            idPrefix: nil,
            domainSelection: { .domain($0) },
            ipAddressSelection: { .ipAddress($0) }
        )
        let pinnedItems = pinnedBuckets.map { bucket in
            PacketSourceListItem(
                id: "pin:\(bucket.pin.id.rawValue)",
                title: bucket.pin.title,
                systemImageName: systemImageName(for: bucket.pin),
                iconFilePath: PacketClientIconPathResolver.iconFilePath(
                    bundlePath: bucket.pin.clientIconFilePath,
                    executablePath: nil
                ),
                count: bucket.packetCount,
                kind: .pin,
                selection: .pinnedItem(bucket.pin.id),
                children: makeDomainItems(
                    domainBuckets: bucket.domainBuckets,
                    ipAddressBuckets: bucket.ipAddressBuckets,
                    idPrefix: "pin:\(bucket.pin.id.rawValue)",
                    domainSelection: { .pinnedItemDomain(bucket.pin.id, $0) },
                    ipAddressSelection: { .pinnedItemIPAddress(bucket.pin.id, $0) }
                )
            )
        }
        let importedFileItems = importedFileBuckets.map { bucket in
            let fileID = bucket.file.id
            return PacketSourceListItem(
                id: "file:\(fileID.rawValue)",
                title: bucket.file.displayName,
                systemImageName: "doc",
                iconFilePath: nil,
                count: bucket.packetCount,
                kind: .folder,
                selection: .file(fileID),
                children: makeScopedChildren(
                    traffic: bucket.traffic,
                    idPrefix: "file:\(fileID.rawValue)",
                    selections: ScopedSelections(
                        apps: .fileApps(fileID),
                        app: { .fileApp(fileID, $0) },
                        appDomain: { .fileAppDomain(fileID, $0, $1) },
                        appIPAddress: { .fileAppIPAddress(fileID, $0, $1) },
                        domains: .fileDomains(fileID),
                        domain: { .fileDomain(fileID, $0) },
                        ipAddress: { .fileIPAddress(fileID, $0) }
                    )
                )
            )
        }

        var roots = [
            PacketSourceListItem(
                id: captureGroupID,
                title: "Capture",
                systemImageName: nil,
                iconFilePath: nil,
                count: nil,
                kind: .group,
                selection: nil,
                children: [
                    PacketSourceListItem(
                        id: overviewItemID,
                        title: "Overview",
                        systemImageName: "chart.bar.xaxis",
                        iconFilePath: nil,
                        count: nil,
                        kind: .favorite,
                        selection: nil,
                        workspaceMode: .overview,
                        children: []
                    ),
                ]
            ),
            // Add Device opens the Device page, which guides connecting an iPhone, iPad or Android device.
            PacketSourceListItem(
                id: devicesGroupID,
                title: "Devices",
                systemImageName: nil,
                iconFilePath: nil,
                count: nil,
                kind: .group,
                selection: nil,
                children: [
                    PacketSourceListItem(
                        id: deviceItemID,
                        title: "Add Device",
                        systemImageName: "plus.circle",
                        iconFilePath: nil,
                        count: nil,
                        kind: .favorite,
                        selection: nil,
                        workspaceMode: .device,
                        children: []
                    ),
                ] + makeDeviceItems(devices)
            ),
            PacketSourceListItem(
                id: favoritesGroupID,
                title: "Favorites",
                systemImageName: nil,
                iconFilePath: nil,
                count: nil,
                kind: .group,
                selection: nil,
                children: [
                    PacketSourceListItem(
                        id: pinnedFolderID,
                        title: "Pinned",
                        systemImageName: "pin.fill",
                        iconFilePath: nil,
                        count: pinnedBuckets.reduce(0) { $0 + $1.packetCount },
                        kind: .folder,
                        selection: .pinned,
                        children: pinnedItems
                    ),
                    PacketSourceListItem(
                        id: "favorite:saved",
                        title: "Saved",
                        systemImageName: "tray.and.arrow.down",
                        iconFilePath: nil,
                        count: savedPacketCount,
                        kind: .favorite,
                        selection: .saved,
                        children: []
                    ),
                ]
            )
        ]

        if !importedFileItems.isEmpty {
            roots.append(PacketSourceListItem(
                id: filesGroupID,
                title: "Files",
                systemImageName: nil,
                iconFilePath: nil,
                count: importedFileBuckets.reduce(0) { $0 + $1.packetCount },
                kind: .group,
                selection: nil,
                children: importedFileItems
            ))
        }

        roots.append(PacketSourceListItem(
            id: allGroupID,
            title: "All",
            systemImageName: nil,
            iconFilePath: nil,
            count: nil,
            kind: .group,
            selection: nil,
            children: [
                PacketSourceListItem(
                    id: appsFolderID,
                    title: "Apps",
                    systemImageName: "folder.fill",
                    iconFilePath: nil,
                    count: appBuckets.reduce(0) { $0 + $1.packetCount },
                    kind: .folder,
                    selection: .apps,
                    children: appItems
                ),
                PacketSourceListItem(
                    id: domainsFolderID,
                    title: "Domains",
                    systemImageName: "globe",
                    iconFilePath: nil,
                    count: domainBuckets.reduce(0) { $0 + $1.packetCount },
                    kind: .folder,
                    selection: .domains,
                    children: domainItems
                ),
            ]
        ))

        return roots
    }

    /// The selections a file's or device's Apps and Domains rows narrow to.
    private struct ScopedSelections {
        let apps: PacketSourceListSelection
        let app: (PacketSourceClientKey) -> PacketSourceListSelection
        let appDomain: (PacketSourceClientKey, PacketSourceDomainKey) -> PacketSourceListSelection
        let appIPAddress: (PacketSourceClientKey, PacketSourceIPAddressKey) -> PacketSourceListSelection
        let domains: PacketSourceListSelection
        let domain: (PacketSourceDomainKey) -> PacketSourceListSelection
        let ipAddress: (PacketSourceIPAddressKey) -> PacketSourceListSelection
    }

    // Apps (when there are any) and Domains under one file or device, each row scoped to it.
    private static func makeScopedChildren(
        traffic: ScopedTrafficBucket,
        idPrefix: String,
        selections: ScopedSelections
    ) -> [PacketSourceListItem] {
        let appChildren = traffic.orderedAppBuckets.map { appBucket in
            let appKey = appBucket.identity.key
            return PacketSourceListItem(
                id: "\(idPrefix):app:\(appKey.rawValue)",
                title: appBucket.identity.displayName,
                systemImageName: "app",
                iconFilePath: appBucket.identity.iconFilePath,
                count: appBucket.packetCount,
                kind: .app,
                selection: selections.app(appKey),
                children: makeDomainItems(
                    domainBuckets: appBucket.orderedDomainBuckets,
                    ipAddressBuckets: appBucket.orderedIPAddressBuckets,
                    idPrefix: "\(idPrefix):app:\(appKey.rawValue)",
                    domainSelection: { selections.appDomain(appKey, $0) },
                    ipAddressSelection: { selections.appIPAddress(appKey, $0) }
                )
            )
        }
        var children: [PacketSourceListItem] = []
        if !appChildren.isEmpty {
            children.append(PacketSourceListItem(
                id: "\(idPrefix):apps",
                title: "Apps",
                systemImageName: "folder.fill",
                iconFilePath: nil,
                count: appChildren.reduce(0) { $0 + ($1.count ?? 0) },
                kind: .folder,
                selection: selections.apps,
                children: appChildren
            ))
        }
        children.append(PacketSourceListItem(
            id: "\(idPrefix):domains",
            title: "Domains",
            systemImageName: "globe",
            iconFilePath: nil,
            count: traffic.orderedDomainBuckets.reduce(0) { $0 + $1.packetCount },
            kind: .folder,
            selection: selections.domains,
            children: makeDomainItems(
                domainBuckets: traffic.orderedDomainBuckets,
                ipAddressBuckets: traffic.orderedIPAddressBuckets,
                idPrefix: idPrefix,
                domainSelection: selections.domain,
                ipAddressSelection: selections.ipAddress
            )
        ))
        return children
    }

    // A device with captured traffic narrows packets to it; one only plugged in opens its Device page.
    private static func makeDeviceItems(_ devices: [DeviceRow]) -> [PacketSourceListItem] {
        devices.map { device in
            let idPrefix = "device:\(device.id)"
            let systemImageName = device.kind.systemImageName
            let pluggedDevice = device.isPluggedIn ? PacketSourceDevice(id: device.id, name: device.name, kind: device.kind) : nil
            guard let interfaceID = device.interfaceID, let traffic = device.traffic, traffic.packetCount > 0 else {
                return PacketSourceListItem(
                    id: idPrefix, title: device.name, systemImageName: systemImageName, iconFilePath: nil, count: nil,
                    kind: .favorite, selection: nil, workspaceMode: .device, device: pluggedDevice, children: []
                )
            }
            return PacketSourceListItem(
                id: idPrefix,
                title: device.name,
                systemImageName: systemImageName,
                iconFilePath: nil,
                count: traffic.packetCount,
                kind: .folder,
                selection: .device(interfaceID, .allPackets),
                device: pluggedDevice,
                children: makeScopedChildren(
                    traffic: traffic,
                    idPrefix: idPrefix,
                    selections: ScopedSelections(
                        apps: .device(interfaceID, .apps),
                        app: { .device(interfaceID, .app($0)) },
                        appDomain: { .device(interfaceID, .appDomain($0, $1)) },
                        appIPAddress: { .device(interfaceID, .appIPAddress($0, $1)) },
                        domains: .device(interfaceID, .domains),
                        domain: { .device(interfaceID, .domain($0)) },
                        ipAddress: { .device(interfaceID, .ipAddress($0)) }
                    )
                )
            )
        }
    }

    private static func makeDomainItems(
        domainBuckets: [DomainBucket],
        ipAddressBuckets: [IPAddressBucket],
        idPrefix: String?,
        domainSelection: (PacketSourceDomainKey) -> PacketSourceListSelection,
        ipAddressSelection: (PacketSourceIPAddressKey) -> PacketSourceListSelection
    ) -> [PacketSourceListItem] {
        let ipAddressItems = ipAddressBuckets.map { bucket in
            PacketSourceListItem(
                id: itemID(prefix: idPrefix, kind: "ip", key: bucket.identity.key.rawValue),
                title: bucket.identity.displayName,
                systemImageName: "network",
                iconFilePath: nil,
                count: bucket.packetCount,
                kind: .domain,
                selection: ipAddressSelection(bucket.identity.key),
                children: []
            )
        }

        return domainBuckets.map { bucket in
            PacketSourceListItem(
                id: itemID(prefix: idPrefix, kind: "domain", key: bucket.identity.key.rawValue),
                title: bucket.identity.displayName,
                systemImageName: "network",
                iconFilePath: nil,
                count: bucket.packetCount,
                kind: .domain,
                selection: domainSelection(bucket.identity.key),
                children: bucket.identity.key.isMissingDomain ? ipAddressItems : []
            )
        }
    }

    private static func itemID(prefix: String?, kind: String, key: String) -> String {
        if let prefix {
            return "\(prefix):\(kind):\(key)"
        }

        return "\(kind):\(key)"
    }

    private static func systemImageName(for pin: PacketPin) -> String {
        switch pin.kind {
        case .domain:
            return "globe"
        case .ip:
            return "network"
        case .client:
            return "app"
        }
    }
}
