//
//  BugReportDiagnostics.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation
import PcapPlusPlusCore

/// The app's state at one moment, read on the main queue for a bug report's diagnostics. Only what helps debugging
/// and says nothing about the user: versions, models, settings, the capture's state and counts, never packets,
/// addresses, file names or device names.
struct BugReportDiagnosticsContext {
    var about: TCPViewerAboutInfo = .current
    var osVersion: String = BugReportSender.osVersion()
    /// "Free" or "PRO (standard_license)"; never the license's email.
    var plan: String
    var helper: TCPViewerNetworkHelperToolSnapshot?
    var mcpServer: String
    var tlsKeyLog: String
    var settings: [String]
    /// The live capture, when a window is open.
    var liveCapture: CaptureSessionState?
    var captureFilter: String
    /// "live" or "file", one per tab, and whether it's split.
    var tabs: [String]
    var iosInventory: IOSDeviceInventory?
    var androidInventory: AndroidDeviceInventory?
    /// Personal values TCP Viewer knows of and what replaces them: the license's email and device ID, device names,
    /// UDIDs and serials. The Mac's own (user and computer names, home) are always added.
    var knownValues: [(String, String)] = []

    /// The two lines a report starts with (the GitHub issue's environment too).
    var environment: [String] {
        [
            "TCP Viewer \(about.appVersion) (\(about.buildVersion)), \(plan)",
            "macOS \(osVersion), \(about.hardwareModel), \(about.architecture)",
        ]
    }
}

/// Report a Bug's "Attach diagnostics": a few text files that help us debug without anything personal. Every file
/// goes through `TCPViewerRedactor` last, in case something slipped through.
enum BugReportDiagnostics {
    /// The most a log contributes, from its end (the newest lines).
    static let maxLogBytes = 256 * 1024
    private static let queue = DispatchQueue(label: "com.proxyman.tcpviewer.BugReportDiagnostics", qos: .userInitiated)

    /// The files, redacted, the empty ones left out; `completion` runs on the main queue. Reading the logs and
    /// redacting them (megabytes of regexes) happens off the main queue.
    static func collect(
        _ context: BugReportDiagnosticsContext,
        logsDirectoryURL: URL = TCPViewerUserDataDirectory.shared.logsDirectoryURL,
        appLog: TCPViewerAppLog = .shared,
        completion: @escaping ([String: String]) -> Void
    ) {
        let state = stateFiles(context)
        // After the app log's pending writes, so lines logged just before are on disk.
        appLog.afterPendingWrites { registeredValues in
            queue.async {
                var files = state
                for (name, text) in logFiles(in: logsDirectoryURL) { files[name] = text }
                // The devices seen earlier this launch too: a status line can still name one that was unplugged.
                let redactor = TCPViewerRedactor(knownValues: TCPViewerRedactor.macValues() + context.knownValues + registeredValues)
                let redacted = files.mapValues(redactor.redact).filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                DispatchQueue.main.async { completion(redacted) }
            }
        }
    }

    /// app.txt, capture.txt and devices.txt (not yet redacted).
    static func stateFiles(_ context: BugReportDiagnosticsContext) -> [String: String] {
        [
            "app.txt": app(context),
            "capture.txt": capture(context),
            "devices.txt": devices(context),
        ]
    }

    // app.txt: the environment, the Helper Tool, MCP, the TLS key log and the settings.
    static func app(_ context: BugReportDiagnosticsContext) -> String {
        var lines = context.environment
        lines.append("Bundle: \(context.about.bundleIdentifier)")
        lines.append("Locale: \(Locale.current.identifier), time zone offset \(TimeZone.current.secondsFromGMT() / 3600)h")
        if let helper = context.helper {
            lines.append("Helper Tool: \(helper.status.rawValue), authorization \(helper.authorizationStatus.logDescription), "
                         + "installed \(helper.installedHelperToolVersion ?? "none")")
            if let diagnostics = helper.diagnosticDescription { lines.append("Helper Tool details: \(diagnostics)") }
        }
        lines.append("MCP server: \(context.mcpServer)")
        lines.append("TLS key log: \(context.tlsKeyLog)")
        lines += context.settings.map { "Setting: \($0)" }
        return lines.joined(separator: "\n")
    }

    // capture.txt: the tabs and the live capture's phase, interfaces, counts and last error.
    static func capture(_ context: BugReportDiagnosticsContext) -> String {
        var lines = ["Tabs: \(context.tabs.isEmpty ? "none" : context.tabs.joined(separator: ", "))"]
        guard let session = context.liveCapture else {
            lines.append("Live capture: no window open")
            return lines.joined(separator: "\n")
        }
        let health = session.health
        lines += [
            "Live capture: \(session.phase.rawValue)",
            "Interface: selected \(session.selectedInterfaceID ?? "none"), Mac's route \(session.activeInterfaceID ?? "none"), "
                + "attached \(health.attachedInterfaceIDs.isEmpty ? "none" : health.attachedInterfaceIDs.joined(separator: " "))",
            "Capture filter: \(context.captureFilter.isEmpty ? "none" : context.captureFilter)",
            "Packets: \(session.capturedPacketCount) in the table, \(health.packetsReceived) received, "
                + "\(health.packetsDropped) dropped, \(health.packetsDroppedByInterface) dropped by the interface",
            "Status: \(session.statusMessage)",
        ]
        if let error = session.lastError { lines.append("Last error: \(error.code.rawValue): \(error.message)") }
        // Interface IDs and kinds only: their names and descriptions can hold a device's name, their addresses the network.
        lines.append("Interfaces (\(session.interfaceInventory.count)):")
        for interface in session.interfaceInventory {
            var traits = [interface.linkType.rawValue, interface.availability.rawValue]
            if interface.isLoopback { traits.append("loopback") }
            if let reason = interface.availabilityReason { traits.append(reason) }
            lines.append("- \(interface.id): \(traits.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    // devices.txt: the device tools' state and each device's model and OS under its tag.
    static func devices(_ context: BugReportDiagnosticsContext) -> String {
        var lines: [String] = []
        if let inventory = context.iosInventory {
            lines.append("iPhone and iPad tools: \(String(describing: inventory.tools))")
            for device in inventory.devices {
                let developerMode = switch device.developerMode {
                case .enabled: "on"
                case .disabled: "off"
                case .unknown: "unknown"
                }
                lines.append("- \(tag(device)): \(device.modelName ?? device.kindName), \(device.platformName) \(device.osVersion ?? "?"), "
                             + "trusted \(device.isPaired ? "yes" : "no"), Developer Mode \(developerMode)")
            }
            if inventory.devices.isEmpty { lines.append("- none connected") }
        } else {
            lines.append("iPhone and iPad tools: not checked yet")
        }
        if let inventory = context.androidInventory {
            lines.append("Android tools: \(String(describing: inventory.tools))")
            for device in inventory.devices {
                let link = device.isEmulator ? "emulator" : device.isUSB ? "USB" : "Wi-Fi"
                lines.append("- \(tag(device)): \(device.model ?? "?"), Android \(device.osVersion ?? "?"), \(link), "
                             + "\(String(describing: device.connectionState)), root \(String(describing: device.rootAccess))")
            }
            if inventory.devices.isEmpty { lines.append("- none connected") }
        } else {
            lines.append("Android tools: not checked yet")
        }
        return lines.joined(separator: "\n")
    }

    // An iPhone's or iPad's tag: "iPhone#7f3a".
    static func tag(_ device: IOSDevice) -> String { TCPViewerRedactor.deviceTag(kind: device.kindName, id: device.udid) }

    // An Android device's tag: "android#2b1c", "emulator#09ad".
    static func tag(_ device: AndroidDevice) -> String {
        TCPViewerRedactor.deviceTag(kind: device.isEmulator ? "emulator" : "android", id: device.serial)
    }

    /// The devices' names, UDIDs and serials, each replaced by its tag, so a log line that names one still says which.
    static func knownValues(ios: IOSDeviceInventory?, android: AndroidDeviceInventory?) -> [(String, String)] {
        var values: [(String, String)] = []
        for device in ios?.devices ?? [] {
            values.append((device.udid, tag(device)))
            // A device still called "iPhone" says nothing, and replacing that word would garble every line.
            let generic = [device.kindName, device.modelName].compactMap { $0?.lowercased() }
            if !generic.contains(device.name.lowercased()) { values.append((device.name, tag(device))) }
        }
        for device in android?.devices ?? [] {
            values.append((device.serial, tag(device)))
            // An emulator's name is its AVD's or model's; a phone's is the one its owner gave it.
            if !device.isEmulator, device.name != device.model { values.append((device.name, tag(device))) }
        }
        return values
    }

    /// Every `.log` file in TCP Viewer's Logs folder (the app's own, the Helper Tool's, Wireshark's), its newest
    /// `maxLogBytes` each.
    static func logFiles(in directory: URL, fileManager: FileManager = .default) -> [String: String] {
        let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        var files: [String: String] = [:]
        for url in urls where url.pathExtension == "log" {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let text = tail(of: url, maxBytes: maxLogBytes) else { continue }
            files[url.lastPathComponent] = text
        }
        return files
    }

    /// The file's last `maxBytes`, from the start of a line.
    static func tail(of url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = "…\n" + text[text.index(after: newline)...]
        }
        return text
    }
}
