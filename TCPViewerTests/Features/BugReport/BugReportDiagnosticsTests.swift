//
//  BugReportDiagnosticsTests.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation
import PcapPlusPlusCore
import Testing
@testable import TCPViewer

struct BugReportDiagnosticsTests {
    static let iPhone = IOSDevice(udid: "00008110-001A2B3C4D5E801E", name: "Jane's iPhone", modelName: "iPhone 17 Pro", isIPad: false,
                                  osVersion: "27.1", developerMode: .enabled, isPaired: true)
    static let pixel = AndroidDevice(serial: "R58M123ABC", connectionState: .ready, isUSB: true, name: "Jane's Pixel",
                                     model: "Pixel 10", osVersion: "17", rootAccess: .su)

    static func context(liveCapture: CaptureSessionState? = nil) -> BugReportDiagnosticsContext {
        let ios = IOSDeviceInventory(tools: .ready, devices: [iPhone])
        let android = AndroidDeviceInventory(tools: .ready, devices: [pixel])
        return BugReportDiagnosticsContext(
            about: TCPViewerAboutInfo(bundleInfo: ["CFBundleShortVersionString": "1.23.0", "CFBundleVersion": "123",
                                                   "CFBundleIdentifier": "com.proxyman.tcpviewer"],
                                      operatingSystemVersion: "27.2", hardwareModel: "Mac16,1", architecture: "arm64"),
            osVersion: "27.2 (26B123)", plan: "PRO (standard_license)", helper: nil, mcpServer: "off", tlsKeyLog: "not configured",
            settings: ["appearance system"], liveCapture: liveCapture, captureFilter: "host 203.0.113.9", tabs: ["live", "file (split)"],
            iosInventory: ios, androidInventory: android,
            knownValues: BugReportDiagnostics.knownValues(ios: ios, android: android) + [("jane@example.com", "[email]")]
        )
    }

    @Test func stateFilesDescribeTheAppAndDevicesWithoutNamingThem() throws {
        var session = CaptureSessionState.idle
        session.phase = .failed
        session.selectedInterfaceID = "en0"
        session.lastError = TCPViewerCoreError(code: .liveSessionStartFailed, message: "BPF busy")
        let files = BugReportDiagnostics.stateFiles(Self.context(liveCapture: session))

        let app = try #require(files["app.txt"])
        #expect(app.hasPrefix("TCP Viewer 1.23.0 (123), PRO (standard_license)\nmacOS 27.2 (26B123), Mac16,1, arm64"))
        let capture = try #require(files["capture.txt"])
        #expect(capture.contains("Tabs: live, file (split)"))
        #expect(capture.contains("Live capture: failed"))
        #expect(capture.contains("Last error: liveSessionStartFailed: BPF busy"))
        let devices = try #require(files["devices.txt"])
        #expect(devices.contains("\(BugReportDiagnostics.tag(Self.iPhone)): iPhone 17 Pro, iOS 27.1, trusted yes, Developer Mode on"))
        #expect(devices.contains("\(BugReportDiagnostics.tag(Self.pixel)): Pixel 10, Android 17, USB"))
        for text in files.values {
            #expect(!text.contains("Jane"))
            #expect(!text.contains(Self.iPhone.udid))
            #expect(!text.contains(Self.pixel.serial))
        }
    }

    @Test func collectRedactsLogsAndStateAndLeavesEmptyFilesOut() async throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try "helper ok for jane@example.com via 192.168.1.4\nopened Jane's iPhone 00008110-001A2B3C4D5E801E\n"
            .write(to: folder.appendingPathComponent("network-helper.log"), atomically: true, encoding: .utf8)
        try "".write(to: folder.appendingPathComponent("empty.log"), atomically: true, encoding: .utf8)
        try "not a log".write(to: folder.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try "Selected Old Phone.\n".write(to: folder.appendingPathComponent("status.log"), atomically: true, encoding: .utf8)
        let appLog = TCPViewerAppLog(logsDirectoryURL: folder.appendingPathComponent("app-logs"))
        // Plugged in earlier this launch, gone now: still redacted.
        appLog.register([("Old Phone", "iPhone#dead")])

        let files = await withCheckedContinuation { continuation in
            BugReportDiagnostics.collect(Self.context(), logsDirectoryURL: folder, appLog: appLog) { continuation.resume(returning: $0) }
        }

        #expect(Set(files.keys) == ["app.txt", "capture.txt", "devices.txt", "network-helper.log", "status.log"])
        #expect(files["status.log"] == "Selected iPhone#dead.\n")
        let helper = try #require(files["network-helper.log"])
        #expect(helper == "helper ok for [email] via [IPv4 private]\nopened \(BugReportDiagnostics.tag(Self.iPhone)) \(BugReportDiagnostics.tag(Self.iPhone))\n")
        #expect(try #require(files["capture.txt"]).contains("Live capture: no window open"))
    }

    @Test func aDeviceStillCalledIPhoneDoesntGarbleOtherLines() {
        var device = Self.iPhone
        device.name = "iPhone"
        let values = BugReportDiagnostics.knownValues(ios: IOSDeviceInventory(tools: .ready, devices: [device]), android: nil)
        #expect(values.map(\.0) == [device.udid])
    }

    @Test func tailKeepsTheNewestWholeLines() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("big.log")
        try (1...100).map { "line \($0)" }.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let tail = try #require(BugReportDiagnostics.tail(of: url, maxBytes: 30))
        #expect(tail.hasPrefix("…\n"))
        #expect(tail.hasSuffix("line 100"))
        #expect(!tail.dropFirst(2).hasPrefix("ine"))
    }

    @Test func gitHubIssueIsFilledInRedactedAndFitsGitHubsLink() throws {
        let redactor = TCPViewerRedactor(knownValues: [])
        let issue = BugReportGitHubIssue(description: "Capture stops on 10.0.0.2\nMail me at jane@example.com",
                                         environment: ["TCP Viewer 1.23.0 (123), Free"], redactor: redactor)
        #expect(issue.title == "[Bug] Capture stops on [IPv4 private]")
        #expect(issue.body.contains("- TCP Viewer 1.23.0 (123), Free"))
        #expect(issue.body.contains("Mail me at [email]"))
        let components = try #require(URLComponents(url: issue.url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/ProxymanApp/TCPViewer/issues/new")
        #expect(components.queryItems?.first { $0.name == "labels" }?.value == "bug")
        #expect(components.queryItems?.first { $0.name == "body" }?.value == issue.body)
        #expect(!issue.shortened)

        let long = BugReportGitHubIssue(description: String(repeating: "word & more # ", count: 2_000), environment: [], redactor: redactor)
        #expect(long.shortened)
        #expect(long.url.absoluteString.count <= BugReportGitHubIssue.maxURLLength)
    }
}

struct TCPViewerAppLogTests {
    @Test func eachLaunchKeepsTheLastOnesLogAndLinesAreRedactedOneLineEach() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TCPViewerAppLog(logsDirectoryURL: folder, knownValues: [("Jane Doe", "[user]")])

        log.startLaunch(header: ["TCP Viewer 1.0 (1)"])
        log.error("capture", "failed for Jane Doe on 8.8.8.8\nsecond line")
        log.startLaunch(header: ["TCP Viewer 1.0 (2)"])
        log.flush()

        let current = try String(contentsOf: log.fileURL, encoding: .utf8)
        let previous = try String(contentsOf: log.previousFileURL, encoding: .utf8)
        #expect(current.hasSuffix(" INFO launch: TCP Viewer 1.0 (2)\n"))
        #expect(previous.contains(" INFO launch: TCP Viewer 1.0 (1)\n"))
        #expect(previous.contains(" ERROR capture: failed for [user] on [IPv4] second line\n"))
        #expect(previous.components(separatedBy: "\n").count == 3)
    }

    @Test func registeredDevicesStayRedactedAndWritesCanBeStopped() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let logs = folder.appendingPathComponent("Logs")
        let log = TCPViewerAppLog(logsDirectoryURL: logs, knownValues: [])
        log.register([("Jane's iPhone", "iPhone#1a2b")])
        log.error("capture", "Selected Jane's iPhone.")
        log.flush()
        #expect(try String(contentsOf: log.fileURL, encoding: .utf8).hasSuffix(" ERROR capture: Selected iPhone#1a2b.\n"))

        // Factory Reset deletes the folder: nothing may bring it back.
        log.setWritesEnabled(false)
        try FileManager.default.removeItem(at: logs)
        log.info("app", "quit")
        log.flush()
        #expect(!FileManager.default.fileExists(atPath: logs.path))
    }

    @Test func aBusyLaunchRotatesInsteadOfGrowingForever() throws {
        let folder = try BugReportSubmissionTests.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TCPViewerAppLog(logsDirectoryURL: folder, knownValues: [], maxFileBytes: 400)
        for index in 0..<50 { log.info("test", "event number \(index) with some padding text") }
        log.flush()

        let current = try #require(try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.size] as? Int)
        let previous = try #require(try FileManager.default.attributesOfItem(atPath: log.previousFileURL.path)[.size] as? Int)
        #expect(current <= 400)
        #expect(previous <= 400)
        #expect(try String(contentsOf: log.fileURL, encoding: .utf8).contains("event number 49"))
    }
}
