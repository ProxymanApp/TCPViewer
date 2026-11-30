//
//  AttachedInterfaceCaptureTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Darwin
import Foundation
import Testing
@testable import PcapPlusPlusCore

/// A USB iPhone's rvi interface joins a running capture: its packets share the store, and it can leave on its own.
@Suite(.serialized)
struct AttachedInterfaceCaptureTests {
    @Test func attachedDevicePacketsJoinTheRunningCapture() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet, "rvi0": Libpcap.dltPKTAP])
        let session = makeSession(backend: backend)
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()

        try session.attachInterface("rvi0")
        #expect(session.healthSnapshot.attachedInterfaces == ["rvi0"])
        backend.deliver(Self.devicePacket(processName: "Weather"), to: "rvi0")
        backend.deliver(Self.ethernetFrame, to: "en0")
        #expect(recorder.waitForCount(2))

        let summaries = recorder.summaries.map { NativeBridgeMapper.packetSummary($0, source: .live) }
        let device = try #require(summaries.first { $0.interfaceID == "rvi0" })
        let mac = try #require(summaries.first { $0.interfaceID == "en0" })
        #expect(device.client?.name == "Weather")
        #expect(device.captureMetadata.linkType == .ethernet)
        #expect(mac.client == nil)
        #expect(Set(summaries.map(\.packetNumber)) == [1, 2])

        try session.stop()
        #expect(backend.closedInterfaces.sorted() == ["en0", "rvi0"])
    }

    @Test func detachingADeviceKeepsTheCaptureRunning() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet, "rvi0": Libpcap.dltPKTAP])
        let session = makeSession(backend: backend)
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()
        try session.attachInterface("rvi0")

        session.detachInterface("rvi0")
        #expect(session.healthSnapshot.attachedInterfaces.isEmpty)
        #expect(backend.closedInterfaces == ["rvi0"])

        backend.deliver(Self.ethernetFrame, to: "en0")
        #expect(recorder.waitForCount(1))
        try session.stop()
    }

    @Test func unpluggedDeviceDropsOnlyItself() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet, "rvi0": Libpcap.dltPKTAP])
        let session = makeSession(backend: backend)
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        let failures = SummaryRecorder()
        session.errorHandler = { _ in failures.append([]) }
        try session.start()
        try session.attachInterface("rvi0")

        backend.fail("rvi0", message: "The device is not connected")
        #expect(backend.waitUntilClosed("rvi0"))
        #expect(session.healthSnapshot.attachedInterfaces.isEmpty)

        backend.deliver(Self.ethernetFrame, to: "en0")
        #expect(recorder.waitForCount(1))
        #expect(failures.summaries.isEmpty)
        try session.stop()
    }

    // rvictl gives the next device the same rvi0: each attach records its own identifier.
    @Test func attachedPacketsCarryTheIdentifierTheyWereAttachedAs() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet, "rvi0": Libpcap.dltPKTAP])
        let session = makeSession(backend: backend)
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()

        try session.attachInterface("rvi0", recordedAs: "rvi@DEVICE-A")
        #expect(session.healthSnapshot.attachedInterfaces == ["rvi@DEVICE-A"])
        backend.deliver(Self.devicePacket(processName: "Weather"), to: "rvi0")
        #expect(recorder.waitForCount(1))
        try session.stop()

        let summary = NativeBridgeMapper.packetSummary(try #require(recorder.summaries.first), source: .live)
        #expect(summary.interfaceID == "rvi@DEVICE-A")
        #expect(summary.captureMetadata.interfaceName == "rvi0")
    }

    // Apple's libpcap can't filter PKTAP handles, so the loop applies the capture filter to the device's frames.
    @Test func captureFilterAppliesToDeviceFrames() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet, "rvi0": Libpcap.dltPKTAP])
        let session = makeSession(backend: backend, captureFilter: "tcp")
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()
        try session.attachInterface("rvi0")

        backend.deliver(Self.devicePacket(processName: "Weather"), to: "rvi0")
        backend.deliver(PKTAPTestHeader.make(processID: 7, processName: "Safari") + Self.tcpFrame, to: "rvi0")
        #expect(recorder.waitForCount(1))
        try session.stop()

        // Only the TCP frame got through: the UDP one was filtered out, not stored.
        #expect(recorder.summaries.count == 1)
        #expect(NativeBridgeMapper.packetSummary(try #require(recorder.summaries.first), source: .live).client?.name == "Safari")
    }

    // An Android device's tcpdump sends everything, so the loop applies the capture filter to its stream too.
    @Test func captureFilterAppliesToPacketStreams() throws {
        let session = makeSession(backend: PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet]), captureFilter: "tcp")
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()
        let pipe = Pipe()
        try session.attachPacketStream("adb:emulator-5554", fileHandle: pipe.fileHandleForReading)

        try pipe.fileHandleForWriting.write(contentsOf: PcapStreamTestData.fileHeader(linkType: Libpcap.linktypeLinuxSLL2))
        try pipe.fileHandleForWriting.write(contentsOf: PcapStreamTestData.record(Self.sll2Packet))
        try pipe.fileHandleForWriting.write(contentsOf: PcapStreamTestData.record(Self.sll2Header + Self.tcpFrame.dropFirst(14)))
        #expect(recorder.waitForCount(1))
        try pipe.fileHandleForWriting.close()
        #expect(waitUntil { session.healthSnapshot.attachedInterfaces.isEmpty })
        try session.stop()

        // Only the TCP packet got through: the UDP one was filtered out, not stored.
        #expect(recorder.summaries.count == 1)
        #expect(NativeBridgeMapper.packetSummary(try #require(recorder.summaries.first), source: .live).transportHint == .tcp)
    }

    @Test func attachingWithoutARunningCaptureFails() {
        let session = makeSession(backend: PerInterfaceCaptureBackend(linkTypes: [:]))
        #expect(throws: NSError.self) { try session.attachInterface("rvi0") }
    }

    // An Android device's tcpdump arrives as a pcap stream (LINUX_SLL2) and leaves when adb closes it.
    @Test func packetStreamJoinsTheCaptureAndLeavesWhenItEnds() throws {
        let backend = PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet])
        let session = makeSession(backend: backend)
        let recorder = SummaryRecorder()
        session.packetHandler = recorder.append
        try session.start()

        let pipe = Pipe()
        try session.attachPacketStream("adb:emulator-5554", fileHandle: pipe.fileHandleForReading)
        #expect(session.healthSnapshot.attachedInterfaces == ["adb:emulator-5554"])
        try pipe.fileHandleForWriting.write(contentsOf: PcapStreamTestData.fileHeader(linkType: Libpcap.linktypeLinuxSLL2))
        try pipe.fileHandleForWriting.write(contentsOf: PcapStreamTestData.record(Self.sll2Packet))
        #expect(recorder.waitForCount(1))
        let device = NativeBridgeMapper.packetSummary(try #require(recorder.summaries.first), source: .live)
        #expect(device.interfaceID == "adb:emulator-5554")
        #expect(device.endpoints.source.address == "192.168.0.1")
        #expect(device.endpoints.destination.port == 53)

        try pipe.fileHandleForWriting.close()
        #expect(waitUntil { session.healthSnapshot.attachedInterfaces.isEmpty })
        backend.deliver(Self.ethernetFrame, to: "en0")
        #expect(recorder.waitForCount(2))
        try session.stop()
    }

    // Detaching must not wait for the device to send anything: an idle stream's reads time out.
    @Test func detachingAnIdlePacketStreamReturns() throws {
        let session = makeSession(backend: PerInterfaceCaptureBackend(linkTypes: ["en0": Libpcap.dltEthernet]))
        try session.start()
        let pipe = Pipe()
        try session.attachPacketStream("adb:emulator-5554", fileHandle: pipe.fileHandleForReading)

        session.detachInterface("adb:emulator-5554")
        #expect(session.healthSnapshot.attachedInterfaces.isEmpty)
        try session.stop()
    }

    @Test func packetStreamWithoutARunningCaptureFails() {
        let session = makeSession(backend: PerInterfaceCaptureBackend(linkTypes: [:]))
        #expect(throws: NSError.self) { try session.attachPacketStream("adb:emulator-5554", fileHandle: Pipe().fileHandleForReading) }
    }

    private func waitUntil(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !condition() {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    private func makeSession(backend: PerInterfaceCaptureBackend, captureFilter: String? = nil) -> PCPPNativeLiveSession {
        PCPPNativeLiveSession(
            interfaceIdentifier: "en0",
            options: PCPPNativeCaptureOptionsDescriptor(
                promiscuousMode: false, snapshotLength: 65_535, kernelBufferSizeBytes: 0, readTimeoutMilliseconds: 50,
                captureFilterExpression: captureFilter, stopMode: "manual", stopValue: 0, fileWritingMode: "disabled",
                captureDirectoryURL: nil, fileNameStem: nil, fileFormat: nil, maxFileSizeBytes: 0, ringFileCount: 0
            ),
            captureBackend: backend,
            dissectionSessionFactory: { throw NativeNSError(.unavailableFeature, "Swift dissector only") }
        )
    }

    // A minimal Ethernet + IPv4 + UDP frame.
    private static let ethernetFrame = Data([
        0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0x08, 0x00,
        0x45, 0x00, 0x00, 0x1c, 0x00, 0x01, 0x00, 0x00, 0x40, 0x11, 0x00, 0x00, 192, 168, 0, 1, 192, 168, 0, 2,
        0x14, 0xe9, 0x00, 0x35, 0x00, 0x08, 0x00, 0x00,
    ])

    private static let tcpFrame = AttachedInterfaceCaptureTestsFrames.tcpFrame
    // A Linux cooked v2 header (IPv4, interface 3, outgoing) before the same IPv4 + UDP packet.
    private static let sll2Header = Data([
        0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x01, 0x04, 0x06,
        0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0x00, 0x00,
    ])
    private static let sll2Packet = sll2Header + ethernetFrame.dropFirst(14)

    private static func devicePacket(processName: String) -> Data {
        PKTAPTestHeader.make(innerLinkType: Libpcap.dltEthernet, interfaceName: "en0", flags: PKTAPHeader.directionOutFlag,
                             processID: 321, processName: processName) + ethernetFrame
    }
}

private final class SummaryRecorder: @unchecked Sendable {
    private let condition = NSCondition()
    private var stored: [PCPPNativePacketSummaryDescriptor] = []

    var summaries: [PCPPNativePacketSummaryDescriptor] { condition.lock(); defer { condition.unlock() }; return stored }

    func append(_ batch: [PCPPNativePacketSummaryDescriptor]) {
        condition.lock()
        stored.append(contentsOf: batch)
        condition.broadcast()
        condition.unlock()
    }

    func waitForCount(_ count: Int) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(2)
        while stored.count < count {
            if !condition.wait(until: deadline) { return false }
        }
        return true
    }
}

/// Serves each interface its own packets, like libpcap handles on different interfaces.
private final class PerInterfaceCaptureBackend: PCPPNativeLiveCaptureBackend, @unchecked Sendable {
    private let condition = NSCondition()
    private let linkTypes: [String: Int32]
    private var names: [Int: String] = [:]
    private var queued: [String: [LibpcapPacketReadResult]] = [:]
    private var broken: Set<String> = []
    private var closed: [String] = []
    private var nextHandle = 1

    init(linkTypes: [String: Int32]) {
        self.linkTypes = linkTypes
    }

    var closedInterfaces: [String] { condition.lock(); defer { condition.unlock() }; return closed }

    func deliver(_ packet: Data, to interface: String) {
        let header = pcap_pkthdr(ts: timeval(tv_sec: 1, tv_usec: 0), caplen: UInt32(packet.count), len: UInt32(packet.count))
        condition.lock()
        queued[interface, default: []].append(.packet(header: header, bytes: packet))
        condition.broadcast()
        condition.unlock()
    }

    func fail(_ interface: String, message: String) {
        condition.lock()
        queued[interface, default: []].append(.failure(message))
        condition.broadcast()
        condition.unlock()
    }

    func waitUntilClosed(_ interface: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(2)
        while !closed.contains(interface) {
            if !condition.wait(until: deadline) { return false }
        }
        return true
    }

    func open(interfaceName: String, options: PCPPNativeCaptureOptionsDescriptor) throws -> OpaquePointer {
        condition.lock()
        defer { condition.unlock() }
        let id = nextHandle
        nextHandle += 1
        names[id] = interfaceName
        return OpaquePointer(bitPattern: id)!
    }

    func read(from handle: OpaquePointer) -> LibpcapPacketReadResult {
        condition.lock()
        defer { condition.unlock() }
        let name = names[Int(bitPattern: UnsafeRawPointer(handle))] ?? ""
        while queued[name, default: []].isEmpty && !broken.contains(name) {
            condition.wait()
        }
        if !queued[name, default: []].isEmpty { return queued[name]!.removeFirst() }
        return .stopped
    }

    func statistics(for handle: OpaquePointer) -> pcap_stat? { pcap_stat() }

    func dataLink(for handle: OpaquePointer) -> Int32 {
        condition.lock()
        defer { condition.unlock() }
        return linkTypes[names[Int(bitPattern: UnsafeRawPointer(handle))] ?? ""] ?? Libpcap.dltEthernet
    }

    func breakLoop(_ handle: OpaquePointer) {
        condition.lock()
        broken.insert(names[Int(bitPattern: UnsafeRawPointer(handle))] ?? "")
        condition.broadcast()
        condition.unlock()
    }

    func close(_ handle: OpaquePointer) {
        condition.lock()
        closed.append(names[Int(bitPattern: UnsafeRawPointer(handle))] ?? "")
        condition.broadcast()
        condition.unlock()
    }
}
