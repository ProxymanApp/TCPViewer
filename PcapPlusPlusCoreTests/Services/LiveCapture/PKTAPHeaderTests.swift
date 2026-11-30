//
//  PKTAPHeaderTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import PcapPlusPlusCore

struct PKTAPHeaderTests {
    @Test func parsesInterfaceDirectionAndProcess() throws {
        let packet = PKTAPTestHeader.make(innerLinkType: Libpcap.dltEthernet, interfaceName: "en0",
                                          flags: PKTAPHeader.directionInFlag, processID: 152, processName: "mDNSResponder")
        let header = try #require(PKTAPHeader(packet: packet))

        #expect(header.length == PKTAPTestHeader.length)
        #expect(header.innerLinkType == Libpcap.dltEthernet)
        #expect(header.deviceInterfaceName == "en0")
        #expect(header.direction == .inbound)
        #expect(header.pcapNGFlags == PKTAPHeader.pcapNGInboundFlag)
        #expect(header.remoteCaptureMetadata.process == PacketClient(pid: 152, name: "mDNSResponder", displayName: "mDNSResponder"))
    }

    @Test func prefersTheEffectiveProcessAndSkipsMissingOnes() throws {
        let delegated = PKTAPTestHeader.make(processID: 80, processName: "nsurlsessiond",
                                             effectiveProcessID: 512, effectiveProcessName: "Weather")
        #expect(PKTAPHeader(packet: delegated)?.processName == "Weather")
        #expect(PKTAPHeader(packet: delegated)?.processID == 512)

        // Broadcasts arrive with pid -1 and no name: no client rather than a made-up one.
        let broadcast = PKTAPTestHeader.make(processID: -1, processName: "")
        let header = try #require(PKTAPHeader(packet: broadcast))
        #expect(header.processName == nil)
        #expect(header.remoteCaptureMetadata.process == nil)
        #expect(header.direction == nil)
    }

    @Test func rejectsHeadersThatDoNotFitThePacket() {
        #expect(PKTAPHeader(packet: Data([1, 2, 3])) == nil)
        var tooLong = PKTAPTestHeader.make()
        tooLong.replaceSubrange(0..<4, with: PKTAPTestHeader.littleEndian(UInt32(PKTAPTestHeader.length + 1)))
        #expect(PKTAPHeader(packet: tooLong) == nil)
        var tooShort = PKTAPTestHeader.make()
        tooShort.replaceSubrange(0..<4, with: PKTAPTestHeader.littleEndian(4))
        #expect(PKTAPHeader(packet: tooShort) == nil)
    }

    @Test func liveFrameStripsPKTAPAndUsesTheInnerLinkType() {
        let payload = Data([0x45, 0x00, 0x00, 0x14])
        let packet = PKTAPTestHeader.make(innerLinkType: Libpcap.dltRaw, interfaceName: "pdp_ip0") + payload
        let frame = LiveCaptureFrame.make(bytes: packet, originalLength: packet.count + 100, linkLayerType: Libpcap.dltPKTAP)

        #expect(frame.bytes == payload)
        #expect(frame.linkLayerType == Libpcap.dltRaw)
        #expect(frame.originalLength == payload.count + 100)
        #expect(frame.header?.deviceInterfaceName == "pdp_ip0")
    }

    @Test func liveFramePassesOtherLinkTypesThrough() {
        let packet = PKTAPTestHeader.make() + Data([1, 2, 3])
        let ethernet = LiveCaptureFrame.make(bytes: packet, originalLength: packet.count, linkLayerType: Libpcap.dltEthernet)
        #expect(ethernet.bytes == packet)
        #expect(ethernet.linkLayerType == Libpcap.dltEthernet)
        #expect(ethernet.header == nil)

        // A malformed PKTAP packet is kept whole instead of dropped.
        let malformed = Data([0xff, 0xff, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 9])
        let kept = LiveCaptureFrame.make(bytes: malformed, originalLength: malformed.count, linkLayerType: Libpcap.dltPKTAP)
        #expect(kept.bytes == malformed)
        #expect(kept.linkLayerType == Libpcap.dltPKTAP)
    }

    @Test func onlyRemoteVirtualInterfacesUsePKTAP() {
        #expect(Libpcap.isRemoteVirtualInterface("rvi0"))
        #expect(Libpcap.isRemoteVirtualInterface("rvi12"))
        #expect(!Libpcap.isRemoteVirtualInterface("en0"))
        #expect(!Libpcap.isRemoteVirtualInterface("pktap0"))
    }
}

/// Builds the 156-byte `struct pktap_header` an iOS device's rvi interface sends (layout from xnu bsd/net/pktap.h).
enum PKTAPTestHeader {
    static let length = 156

    static func make(
        innerLinkType: Int32 = Libpcap.dltEthernet,
        interfaceName: String = "en0",
        flags: UInt32 = 0,
        processID: Int32 = -1,
        processName: String = "",
        effectiveProcessID: Int32 = -1,
        effectiveProcessName: String = ""
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        write(littleEndian(UInt32(length)), at: 0, into: &bytes)
        write(littleEndian(1), at: 4, into: &bytes)
        write(littleEndian(UInt32(bitPattern: innerLinkType)), at: 8, into: &bytes)
        write(Array(interfaceName.utf8.prefix(23)), at: 12, into: &bytes)
        write(littleEndian(flags), at: 36, into: &bytes)
        write(littleEndian(UInt32(bitPattern: processID)), at: 52, into: &bytes)
        write(Array(processName.utf8.prefix(16)), at: 56, into: &bytes)
        write(littleEndian(UInt32(bitPattern: effectiveProcessID)), at: 84, into: &bytes)
        write(Array(effectiveProcessName.utf8.prefix(16)), at: 88, into: &bytes)
        return Data(bytes)
    }

    static func littleEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8(value >> 24)]
    }

    private static func write(_ value: [UInt8], at offset: Int, into bytes: inout [UInt8]) {
        bytes.replaceSubrange(offset..<offset + value.count, with: value)
    }
}
