//
//  RemoteDeviceEnrichmentTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import Foundation
import PcapPlusPlusCore
import Testing
@testable import TCPViewer

/// iPhone packets name their own process (PKTAP); this Mac's sockets must never be matched against them.
struct RemoteDeviceEnrichmentTests {
    private static let macApp = PacketClient(pid: 77, name: "Safari", displayName: "Safari")
    private static let phoneApp = PacketClient(pid: 412, name: "Weather", displayName: "Weather")

    @Test func iPhonePacketsKeepTheirDeviceProcess() {
        let service = makeService()
        let first = packet(number: 1, interfaceID: "rvi0", client: Self.phoneApp, streamID: 7)
        let second = packet(number: 2, interfaceID: "rvi0", client: nil, streamID: 7)
        let broadcast = packet(number: 3, interfaceID: "rvi0", client: nil, streamID: nil)

        let result = service.enrich([first, second, broadcast], source: .live)

        #expect(result.packets.map(\.client) == [Self.phoneApp, Self.phoneApp, nil])
    }

    // This Mac and the iPhone both see the same mDNS conversation; Wireshark gives both copies one stream number.
    @Test func sameStreamOnTheMacAndTheIPhoneKeepsSeparateClients() {
        let service = makeService()
        let mac = packet(number: 1, interfaceID: "en0", client: nil, streamID: 9)
        let phone = packet(number: 2, interfaceID: "rvi0", client: nil, streamID: 9)

        let result = service.enrich([mac, phone], source: .live)

        #expect(result.packets.map(\.client) == [Self.macApp, nil])
        #expect(result.updates.allSatisfy { !$0.packetIDs.contains(phone.id) })
    }

    @Test func macPacketsStillUseTheMacResolver() {
        let service = makeService()
        let result = service.enrich([packet(number: 1, interfaceID: "en0", client: nil, streamID: 3)], source: .live)
        #expect(result.packets.first?.client == Self.macApp)
    }

    private func makeService() -> PacketMetadataEnrichmentService {
        PacketMetadataEnrichmentService(
            dnsResolutionCache: DNSResolutionCache(maximumRetention: 3_600),
            clientResolver: AlwaysMacClientResolver(client: Self.macApp)
        )
    }

    private func packet(number: UInt64, interfaceID: String, client: PacketClient?, streamID: UInt32?) -> PacketSummary {
        PacketSummary(
            packetNumber: number,
            timestamp: Date(timeIntervalSince1970: TimeInterval(number)),
            source: .live,
            interfaceID: interfaceID,
            transportHint: .udp,
            protocolSummary: "UDP",
            endpoints: PacketEndpoints(
                source: PacketEndpoint(address: "192.168.0.72", port: 52_000),
                destination: PacketEndpoint(address: "17.253.1.1", port: 443)
            ),
            originalLength: 100,
            capturedLength: 100,
            streamID: streamID,
            direction: .outbound,
            infoSummary: "Fixture",
            layers: [],
            decodeStatus: PacketDecodeStatus(kind: .complete),
            captureMetadata: PacketCaptureMetadata(linkType: .ethernet, isTruncated: false),
            client: client
        )
    }
}

/// Matches every packet to a Mac app, as a port-only socket match can.
private final class AlwaysMacClientResolver: PacketClientResolving {
    let client: PacketClient
    init(client: PacketClient) { self.client = client }
    func reset() {}
    func client(for packet: PacketSummary) -> PacketClient? { client }
}
