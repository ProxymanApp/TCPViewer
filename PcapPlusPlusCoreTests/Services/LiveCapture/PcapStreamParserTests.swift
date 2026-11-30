//
//  PcapStreamParserTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import Testing
@testable import PcapPlusPlusCore

/// tcpdump's `-w -` output arrives through adb in chunks of any size.
struct PcapStreamParserTests {
    @Test func packetsComeOutWholeWhateverTheChunking() throws {
        let stream = PcapStreamTestData.fileHeader(linkType: Libpcap.linktypeLinuxSLL2)
            + PcapStreamTestData.record(Data([1, 2, 3]), seconds: 10, fraction: 500)
            + PcapStreamTestData.record(Data([4, 5]), seconds: 11, fraction: 0, originalLength: 60)
        var parser = PcapStreamParser()
        var packets: [(header: pcap_pkthdr, bytes: Data)] = []
        for byte in stream {
            parser.append(Data([byte]))
            while let packet = try parser.nextPacket() { packets.append(packet) }
        }

        #expect(parser.linkLayerType == Libpcap.linktypeLinuxSLL2)
        #expect(packets.map(\.bytes) == [Data([1, 2, 3]), Data([4, 5])])
        #expect(packets.map(\.header.ts.tv_sec) == [10, 11])
        #expect(packets[0].header.ts.tv_usec == 500)
        #expect(packets[1].header.len == 60)
        #expect(!parser.hasPartialData)
    }

    @Test func headerAloneWaitsForPackets() throws {
        var parser = PcapStreamParser()
        parser.append(PcapStreamTestData.fileHeader(linkType: Libpcap.linktypeLinuxSLL))
        #expect(try parser.nextPacket() == nil)
        #expect(parser.linkLayerType == Libpcap.linktypeLinuxSLL)
        parser.append(PcapStreamTestData.record(Data([9])).prefix(10))
        #expect(try parser.nextPacket() == nil)
        #expect(parser.hasPartialData)
    }

    @Test func bigEndianNanosecondStreamsBecomeMicroseconds() throws {
        var stream = Data([0xa1, 0xb2, 0x3c, 0x4d, 0, 2, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 0, 1])
        stream += Data([0, 0, 0, 7, 0, 0x0f, 0x42, 0x40, 0, 0, 0, 1, 0, 0, 0, 1, 0xee])
        var parser = PcapStreamParser()
        parser.append(stream)

        let packet = try #require(try parser.nextPacket())
        #expect(parser.linkLayerType == Libpcap.dltEthernet)
        #expect(packet.header.ts.tv_sec == 7)
        #expect(packet.header.ts.tv_usec == 1_000)
        #expect(packet.bytes == Data([0xee]))
    }

    @Test func textInsteadOfPcapIsRejected() {
        var parser = PcapStreamParser()
        parser.append(Data("su: not found\nplease try again later\n".utf8))
        #expect(throws: NSError.self) { try parser.nextPacket() }
    }

    @Test func oversizedRecordIsRejected() {
        var parser = PcapStreamParser()
        var record = PcapStreamTestData.record(Data())
        record.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(PcapStreamParser.maximumRecordLength + 1).littleEndian) { Data($0) })
        parser.append(PcapStreamTestData.fileHeader(linkType: Libpcap.dltEthernet) + record)
        #expect(throws: NSError.self) { try parser.nextPacket() }
    }
}

/// Little-endian, microsecond pcap, as Android's tcpdump writes it.
enum PcapStreamTestData {
    static func fileHeader(linkType: Int32) -> Data {
        littleEndian(UInt32(0xa1b2_c3d4)) + littleEndian(UInt16(2)) + littleEndian(UInt16(4))
            + littleEndian(UInt32(0)) + littleEndian(UInt32(0)) + littleEndian(UInt32(262_144)) + littleEndian(UInt32(linkType))
    }

    static func record(_ bytes: Data, seconds: UInt32 = 1, fraction: UInt32 = 0, originalLength: UInt32? = nil) -> Data {
        littleEndian(seconds) + littleEndian(fraction) + littleEndian(UInt32(bytes.count))
            + littleEndian(originalLength ?? UInt32(bytes.count)) + bytes
    }

    private static func littleEndian<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
