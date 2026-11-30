//
//  PKTAPHeader.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation

/// What an iOS device's PKTAP header says about one packet: the device process that owns its socket and its direction.
/// A class, so a stored packet without one costs a nil pointer instead of an inline struct of strings.
final class NativeRemoteCaptureMetadata: Sendable, Equatable {
    let process: PacketClient?
    let direction: PacketDirection?

    init(process: PacketClient?, direction: PacketDirection?) {
        self.process = process
        self.direction = direction
    }

    static func == (lhs: NativeRemoteCaptureMetadata, rhs: NativeRemoteCaptureMetadata) -> Bool {
        lhs.process == rhs.process && lhs.direction == rhs.direction
    }
}

/// Hands out one metadata object per process and direction, so a device's packets share it instead of each
/// allocating their own. Owned by one capture loop; bounded so a long capture can't grow it without limit.
struct NativeRemoteCaptureMetadataCache {
    private struct Key: Hashable {
        let processID: Int32?
        let processName: String?
        let direction: PacketDirection?
    }

    private static let limit = 1_024
    private var objects: [Key: NativeRemoteCaptureMetadata] = [:]

    mutating func metadata(for header: PKTAPHeader) -> NativeRemoteCaptureMetadata {
        let key = Key(processID: header.processID, processName: header.processName, direction: header.direction)
        if let object = objects[key] { return object }
        if objects.count >= Self.limit { objects.removeAll(keepingCapacity: true) }
        let object = header.remoteCaptureMetadata
        objects[key] = object
        return object
    }
}

/// Apple's `struct pktap_header` (xnu `bsd/net/pktap.h`), which an iOS device's remote virtual interface (`rvi0`)
/// puts in front of every packet once the capture handle asks for PKTAP.
struct PKTAPHeader: Equatable {
    // pth_flags bits for the packet's direction.
    static let directionInFlag: UInt32 = 0x1
    static let directionOutFlag: UInt32 = 0x2
    // pcapng epb_flags direction values, so Wireshark shows the same direction.
    static let pcapNGInboundFlag: UInt32 = 0x1
    static let pcapNGOutboundFlag: UInt32 = 0x2

    /// Bytes to strip before the packet's own link-layer frame (`pth_length`).
    let length: Int
    /// Link type of the frame after the header (`pth_dlt`): Ethernet for Wi-Fi, raw IP for cellular.
    let innerLinkType: Int32
    /// The device-side interface, such as `en0` (Wi-Fi) or `pdp_ip0` (cellular).
    let deviceInterfaceName: String?
    let flags: UInt32
    let processID: Int32?
    let processName: String?

    // Offsets inside struct pktap_header; a field is read only when pth_length covers it.
    private enum Offset {
        static let linkType = 8
        static let interfaceName = 12
        static let interfaceNameLength = 24
        static let flags = 36
        static let processID = 52
        static let processName = 56
        static let commandLength = 17
        static let effectiveProcessID = 84
        static let effectiveProcessName = 88
    }

    /// The header XNU writes today is 156 bytes; anything far larger is not a PKTAP header.
    private static let maximumLength = 4_096

    /// Parses the header at the start of `packet`; nil when the bytes cannot hold the header they claim.
    init?(packet: Data) {
        // Copy only the header: this runs for every live packet.
        let fixedPart = [UInt8](packet.prefix(Offset.interfaceName))
        guard let declaredLength = Self.uint32(fixedPart, at: 0),
              let linkType = Self.uint32(fixedPart, at: Offset.linkType) else { return nil }
        let length = Int(declaredLength)
        guard length >= Offset.interfaceName, length <= packet.count, length <= Self.maximumLength else { return nil }

        let header = [UInt8](packet.prefix(length))
        self.length = length
        innerLinkType = Int32(bitPattern: linkType)
        deviceInterfaceName = Self.cString(header, at: Offset.interfaceName, maxLength: Offset.interfaceNameLength)
        flags = Self.uint32(header, at: Offset.flags) ?? 0

        // Prefer the effective (responsible) process: a daemon working for an app reports the app there.
        let effectiveID = Self.uint32(header, at: Offset.effectiveProcessID).map { Int32(bitPattern: $0) }
        let effectiveName = Self.cString(header, at: Offset.effectiveProcessName, maxLength: Offset.commandLength)
        let ownID = Self.uint32(header, at: Offset.processID).map { Int32(bitPattern: $0) }
        let ownName = Self.cString(header, at: Offset.processName, maxLength: Offset.commandLength)
        if let effectiveID, effectiveID > 0, let effectiveName {
            processID = effectiveID
            processName = effectiveName
        } else if let ownID, ownID > 0, let ownName {
            processID = ownID
            processName = ownName
        } else {
            processID = nil
            processName = nil
        }
    }

    var direction: PacketDirection? {
        if flags & Self.directionInFlag != 0 { return .inbound }
        if flags & Self.directionOutFlag != 0 { return .outbound }
        return nil
    }

    /// The direction as pcapng epb_flags, which the Wireshark frame tree shows.
    var pcapNGFlags: UInt32? {
        switch direction {
        case .inbound: Self.pcapNGInboundFlag
        case .outbound: Self.pcapNGOutboundFlag
        default: nil
        }
    }

    var remoteCaptureMetadata: NativeRemoteCaptureMetadata {
        let process = processName.map { name in
            PacketClient(pid: processID ?? 0, name: name, displayName: name)
        }
        return NativeRemoteCaptureMetadata(process: process, direction: direction)
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func cString(_ bytes: [UInt8], at offset: Int, maxLength: Int) -> String? {
        guard offset < bytes.count else { return nil }
        let field = bytes[offset..<min(offset + maxLength, bytes.count)]
        let value = String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
}

/// A live packet ready to store: a PKTAP capture loses its header and keeps what it said.
struct LiveCaptureFrame: Equatable {
    let bytes: Data
    let originalLength: Int
    let linkLayerType: Int32
    let header: PKTAPHeader?

    // Strip a PKTAP header so the stored packet is the device's own frame; other link types pass through untouched.
    static func make(bytes: Data, originalLength: Int, linkLayerType: Int32) -> LiveCaptureFrame {
        guard Libpcap.isPKTAP(linkLayerType), let header = PKTAPHeader(packet: bytes) else {
            return LiveCaptureFrame(bytes: bytes, originalLength: originalLength, linkLayerType: linkLayerType, header: nil)
        }
        return LiveCaptureFrame(
            bytes: Data(bytes.dropFirst(header.length)),
            originalLength: max(originalLength - header.length, 0),
            linkLayerType: header.innerLinkType,
            header: header
        )
    }
}
