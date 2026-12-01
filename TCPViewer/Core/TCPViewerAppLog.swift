//
//  TCPViewerAppLog.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import Foundation

/// TCP Viewer's own event log, `Logs/app.log`, which a bug report's diagnostics attach: launches and quits, captures
/// starting, stopping and failing, devices and the license changing state. One line per event, never per packet, so
/// live capture's append path never writes here. Every line is redacted before it reaches the disk.
///
/// The file is bounded: each launch moves the last one's log to `app-previous.log`, and a launch that writes more
/// than `maxFileBytes` does the same mid-way, so the two files hold at most twice that.
final class TCPViewerAppLog {
    static let shared = TCPViewerAppLog(logsDirectoryURL: TCPViewerUserDataDirectory.shared.logsDirectoryURL)
    static let fileName = "app.log"
    static let previousFileName = "app-previous.log"
    static let maxFileBytes = 1_000_000

    enum Level: String {
        case info = "INFO"
        case error = "ERROR"
    }

    private let logsDirectoryURL: URL
    private let fileManager: FileManager
    private let baseKnownValues: [(String, String)]
    /// Names, UDIDs and serials of the devices seen this launch: they stay redacted after a device is unplugged.
    private var registeredValues: [(String, String)] = []
    private var redactor: TCPViewerRedactor
    /// Off while Factory Reset deletes the app's data, so a write can't bring the Logs folder back.
    private var writesEnabled = true
    private let maxFileBytes: Int
    private let now: () -> Date
    private let queue = DispatchQueue(label: "com.proxyman.tcpviewer.AppLog", qos: .utility)
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    /// The current file's size, so a write doesn't stat it; nil until the first write reads it.
    private var currentBytes: Int?

    /// `knownValues`: personal values redacted from every line (this Mac's user and computer names, home folder).
    init(
        logsDirectoryURL: URL,
        fileManager: FileManager = .default,
        knownValues: [(String, String)] = TCPViewerRedactor.macValues(),
        maxFileBytes: Int = TCPViewerAppLog.maxFileBytes,
        now: @escaping () -> Date = Date.init
    ) {
        self.logsDirectoryURL = logsDirectoryURL
        self.fileManager = fileManager
        baseKnownValues = knownValues
        redactor = TCPViewerRedactor(knownValues: knownValues)
        self.maxFileBytes = maxFileBytes
        self.now = now
    }

    var fileURL: URL { logsDirectoryURL.appendingPathComponent(Self.fileName) }
    var previousFileURL: URL { logsDirectoryURL.appendingPathComponent(Self.previousFileName) }

    /// A new launch: the last launch's log becomes `app-previous.log`, and this one starts with `header`'s lines.
    func startLaunch(header: [String]) {
        queue.async {
            self.rotate()
            for line in header { self.write(.info, "launch", line) }
        }
    }

    /// Writes an event line.
    func info(_ category: String, _ message: String) {
        queue.async { self.write(.info, category, message) }
    }

    /// Writes a failure line.
    func error(_ category: String, _ message: String) {
        queue.async { self.write(.error, category, message) }
    }

    /// Adds personal values (a device's name, UDID or serial, and the tag that replaces them) to redact from now on,
    /// for the rest of the launch.
    func register(_ values: [(String, String)]) {
        queue.async {
            let new = values.filter { value in !self.registeredValues.contains { $0.0 == value.0 } }
            guard !new.isEmpty else { return }
            self.registeredValues += new
            self.redactor = TCPViewerRedactor(knownValues: self.baseKnownValues + self.registeredValues)
        }
    }

    /// Runs `completion` on the log's queue once earlier writes are on disk, with the values registered so far
    /// (the diagnostics redact them too).
    func afterPendingWrites(_ completion: @escaping (_ registeredValues: [(String, String)]) -> Void) {
        queue.async { completion(self.registeredValues) }
    }

    /// Stops or resumes writing (Factory Reset).
    func setWritesEnabled(_ enabled: Bool) {
        queue.async { self.writesEnabled = enabled }
    }

    /// Waits for earlier writes (tests).
    func flush() {
        queue.sync {}
    }

    // MARK: Writing (on `queue`)

    // One redacted line, appended; rotates first when the file would pass its limit.
    private func write(_ level: Level, _ category: String, _ message: String) {
        guard writesEnabled else { return }
        let oneLine = message.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        let line = "\(formatter.string(from: now())) \(level.rawValue) \(category): \(redactor.redact(oneLine))\n"
        let data = Data(line.utf8)
        do {
            try fileManager.createDirectory(at: logsDirectoryURL, withIntermediateDirectories: true)
            if currentBytes == nil {
                currentBytes = (try? fileManager.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
            }
            if let bytes = currentBytes, bytes + data.count > maxFileBytes { rotate() }
            if !fileManager.fileExists(atPath: fileURL.path) {
                _ = fileManager.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            currentBytes = (currentBytes ?? 0) + data.count
        } catch {
            // Never let logging break the app; there's nowhere better to report this.
            currentBytes = nil
        }
    }

    // The current file becomes the previous one, replacing it.
    private func rotate() {
        try? fileManager.removeItem(at: previousFileURL)
        if fileManager.fileExists(atPath: fileURL.path) {
            try? fileManager.moveItem(at: fileURL, to: previousFileURL)
        }
        currentBytes = 0
    }
}
