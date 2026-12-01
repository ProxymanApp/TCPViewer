//
//  TCPViewerRedactorTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation
import Testing
@testable import TCPViewer

struct TCPViewerRedactorTests {
    private let redactor = TCPViewerRedactor(knownValues: TCPViewerRedactor.macValues(
        userName: "noah", fullUserName: "Noah Tran", home: "/Users/noah", computerNames: ["Noah's MacBook Pro", "Noahs-MacBook-Pro"]
    ) + [("Noah's iPhone", "iPhone#1a2b"), ("R58M123ABC", "android#9f00")])

    @Test func removesTheMacsOwnNamesAndHome() {
        #expect(redactor.redact("Noah Tran on Noah's MacBook Pro (noahs-macbook-pro)") == "[user] on [mac] ([mac])")
        // Folder and file names with spaces go whole, to the end of the line or a closing quote.
        #expect(redactor.redact("opened /Users/noah/Documents/Acme Corp VPN/office capture.pcapng") == "opened ~/[path]")
        #expect(redactor.redact("file \"/Users/noah/a b.pcap\" is missing") == "file \"~/[path]\" is missing")
        #expect(redactor.redact("log at ~/Library/Logs/x.log") == "log at ~/[path]")
        #expect(redactor.redact("/Users/someone/Desktop") == "~/[path]")
        #expect(redactor.redact("/Volumes/Backup Disk/a.pcap") == "/Volumes/[path]")
        // Whole words only: "noah" inside another word stays.
        #expect(redactor.redact("noahsark devices") == "noahsark devices")
    }

    @Test func replacesKnownDevicesWithTheirTags() {
        #expect(redactor.redact("capture on Noah's iPhone failed") == "capture on iPhone#1a2b failed")
        #expect(redactor.redact("adb -s R58M123ABC shell") == "adb -s android#9f00 shell")
        #expect(redactor.redact("started on en0 + adb:R58M999XYZ") == "started on en0 + adb:[serial]")
    }

    @Test func removesWhatLooksPersonalWhoeverItBelongsTo() {
        #expect(redactor.redact("reply to jane.doe+tcp@mail.example.org") == "reply to [email]")
        #expect(redactor.redact("GET https://api.example.com/v1/users?id=7 failed") == "GET [URL] failed")
        #expect(redactor.redact("resolved shop.example.co.uk and tracker.io.") == "resolved [host] and [host].")
        #expect(redactor.redact("Bonjour Noahs-iPad.local") == "Bonjour [host].local")
        #expect(redactor.redact("device 00008110-001A2B3C4D5E801E") == "device [UDID]")
        #expect(redactor.redact("license device 4F1C2E3D-1234-4ABC-9DEF-0123456789AB") == "license device [UUID]")
        #expect(redactor.redact("mac a4:83:e7:12:34:56") == "mac [MAC]")
        #expect(redactor.redact("router 0:1a:2b:3:4d:5e (arp)") == "router [MAC] (arp)")
        #expect(redactor.redact("adapter A4-83-E7-12-34-56") == "adapter [MAC]")
    }

    @Test func tellsAddressKindsApartAndKeepsLoopback() {
        #expect(redactor.redact("8.8.8.8 192.168.1.20 10.0.0.1 172.20.1.1 169.254.3.4 127.0.0.1") ==
                "[IPv4] [IPv4 private] [IPv4 private] [IPv4 private] [IPv4 link-local] 127.0.0.1")
        #expect(redactor.redact("2001:db8::1 fe80::1c2b:3a4d%en0 ::1") == "[IPv6] [IPv6 link-local] ::1")
        #expect(redactor.redact("filter: host 203.0.113.9 and port 443") == "filter: host [IPv4] and port 443")
    }

    @Test func keepsWhatHelpsDebugging() {
        let lines = [
            "2026-12-01T14:03:55.123Z INFO capture: running on en0, 1200 packets, 0 dropped",
            "Bundle: com.proxyman.tcpviewer",
            "libwireshark version 4.6.9.1, TCP Viewer 1.23.0 (123)",
            "Helper Tool: ready, installed 1.23.0 (123) at /Library/PrivilegedHelperTools/com.proxyman.tcpviewer.helpertool",
            "Info.plist, TCPViewer.app, rvi0, utun3, 14:03:22",
        ]
        for line in lines {
            #expect(redactor.redact(line) == line)
        }
    }

    @Test func deviceTagsAreStableAndDontHoldTheID() {
        let tag = TCPViewerRedactor.deviceTag(kind: "iPhone", id: "00008110-001A2B3C4D5E801E", salt: "salt")
        #expect(tag == TCPViewerRedactor.deviceTag(kind: "iPhone", id: "00008110-001A2B3C4D5E801E", salt: "salt"))
        #expect(tag != TCPViewerRedactor.deviceTag(kind: "iPhone", id: "00008110-001A2B3C4D5E801E", salt: "other"))
        #expect(tag.hasPrefix("iPhone#"))
        #expect(tag.count == "iPhone#".count + 4)
    }
}
