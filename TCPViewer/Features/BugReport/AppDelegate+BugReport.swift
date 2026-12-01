//
//  AppDelegate+BugReport.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit

/// Help › Report a Bug… and the sidebar's Bug button send this up the responder chain to the app delegate.
@objc protocol TCPViewerBugReportResponder {
    func reportBug(_ sender: Any?)
}

extension AppDelegate: TCPViewerBugReportResponder {
    /// Opens the Report a Bug sheet on the main window, with a screenshot of the window taken before the sheet covers it.
    @IBAction func reportBug(_ sender: Any?) {
        let controller = mainWindowController ?? openMainWindow()
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard let window = controller.window else { return }
        if let sheet = window.attachedSheet {
            // Another sheet (the license, a capture prompt) is up: show it rather than stack a second one.
            sheet.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return
        }

        let viewModel = BugReportViewModel(
            email: BugReportViewModel.initialEmail(licenseEmail: TCPViewerLicenseService.shared.status.license?.email),
            sender: BugReportSender.bundled(),
            collectDiagnostics: { [weak self] completion in
                guard let self else { return completion([:]) }
                BugReportDiagnostics.collect(self.bugReportDiagnosticsContext(), completion: completion)
            },
            environment: { [weak self] in self?.bugReportDiagnosticsContext().environment ?? [] }
        )
        let screenshot = BugReportWindowSnapshot.image(of: window)
        let sheetController = BugReportViewController(viewModel: viewModel) { [weak window] in
            window.flatMap(BugReportWindowSnapshot.image(of:))
        }
        let sheet = NSWindow(contentViewController: sheetController)
        sheet.styleMask = [.titled]
        if let screenshot { viewModel.addScreenshot(screenshot) }
        TCPViewerAppLog.shared.info("bug-report", "opened Report a Bug")
        window.beginSheet(sheet)
    }

    /// What the diagnostics say about the app now: read on the main queue, nothing personal kept unredacted.
    func bugReportDiagnosticsContext() -> BugReportDiagnosticsContext {
        let license = TCPViewerLicenseService.shared.status.license
        let windowController = mainWindowController
        let live = windowController?.liveWorkspace.controller.snapshot
        let ios = IOSDeviceMonitor.shared.inventory
        let android = AndroidDeviceMonitor.shared.inventory
        var known = BugReportDiagnostics.knownValues(ios: ios, android: android)
        if let license {
            known += [(license.email, "[email]"), (license.deviceUUID, "[license device]")]
        }
        return BugReportDiagnosticsContext(
            plan: license.map { "PRO (\($0.licenseType.rawValue))" } ?? "Free",
            helper: networkHelperToolManager.snapshot,
            mcpServer: Self.describe(TCPViewerMCPHTTPServer.shared.state, enabled: appConfiguration.isMCPServerEnabled),
            tlsKeyLog: Self.describe(TLSDecryptionStore.shared.status),
            settings: [
                "appearance \(appConfiguration.appearanceTheme.rawValue)",
                "packet font \(Int(appConfiguration.packetFontSize)) pt\(appConfiguration.usesMonospacedPacketFont ? ", monospaced" : "")",
                "packet row height \(Int(appConfiguration.packetRowHeight)) pt",
                "MCP redacts sensitive data \(appConfiguration.mcpRedactsSensitiveData ? "on" : "off")",
                "crash reports \(appConfiguration.sharesCrashReports ? "on" : "off"), analytics \(appConfiguration.sharesAnalytics ? "on" : "off")",
                "confirm before quitting \(appConfiguration.confirmsBeforeQuitting ? "on" : "off")",
            ],
            liveCapture: live?.sessionState,
            captureFilter: live?.filterState.captureFilterText ?? "",
            tabs: windowController?.tabs.map { ($0.isOffline ? "file" : "live") + ($0.isSplitViewVisible ? " (split)" : "") } ?? [],
            iosInventory: ios,
            androidInventory: android,
            knownValues: known
        )
    }

    /// `enabled`: the MCP setting, when known.
    static func describe(_ state: TCPViewerMCPHTTPServerState, enabled: Bool?) -> String {
        switch state {
        case .stopped: enabled.map { $0 ? "enabled, stopped" : "off" } ?? "stopped"
        case .starting: "starting"
        case .running(let port): "running on 127.0.0.1:\(port)"
        case .failed(let message): "failed: \(message)"
        }
    }

    // Whether the TLS key log is set and readable; never its path.
    static func describe(_ status: TLSKeyLogStatus) -> String {
        switch status {
        case .notConfigured: "not configured"
        case .reading: "reading"
        case .ready: "ready"
        case .missing: "file missing"
        case .unreadable(let reason): "unreadable: \(reason)"
        case .notKeyLog: "not a key log"
        }
    }
}

/// Writes the state changes that help explain a bug to the app log, from the notifications the app already posts:
/// the license, devices plugged in or out, the MCP server. Never per packet, and only when something changed.
final class TCPViewerAppLogObserver {
    private let log: TCPViewerAppLog
    private let notificationCenter: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var lastLines: [String: String] = [:]

    init(log: TCPViewerAppLog = .shared, notificationCenter: NotificationCenter = .default) {
        self.log = log
        self.notificationCenter = notificationCenter
    }

    deinit {
        observers.forEach(notificationCenter.removeObserver)
    }

    /// Starts listening; call once at launch, before the device monitors start.
    func start() {
        guard observers.isEmpty else { return }
        observe(TCPViewerLicenseService.statusDidChangeNotification, category: "license") {
            switch TCPViewerLicenseService.shared.status {
            case .authorized(let license): "PRO (\(license.licenseType.rawValue))"
            case .unauthorized(let error): "not activated: \(String(describing: error))"
            }
        }
        observe(IOSDeviceMonitor.didChangeNotification, category: "devices") { [log] in
            guard let inventory = IOSDeviceMonitor.shared.inventory else { return "iPhone tools not checked" }
            // Remembered for the launch: a status line can still name a device after it's unplugged.
            log.register(BugReportDiagnostics.knownValues(ios: inventory, android: nil))
            let devices = inventory.devices.map { "\(BugReportDiagnostics.tag($0)) \($0.platformName) \($0.osVersion ?? "?")" }
            return "iPhone tools \(String(describing: inventory.tools)); \(devices.isEmpty ? "none" : devices.joined(separator: ", "))"
        }
        observe(AndroidDeviceMonitor.didChangeNotification, category: "devices") { [log] in
            guard let inventory = AndroidDeviceMonitor.shared.inventory else { return "Android tools not checked" }
            log.register(BugReportDiagnostics.knownValues(ios: nil, android: inventory))
            let devices = inventory.devices.map { "\(BugReportDiagnostics.tag($0)) \(String(describing: $0.connectionState))" }
            return "Android tools \(String(describing: inventory.tools)); \(devices.isEmpty ? "none" : devices.joined(separator: ", "))"
        }
        observe(TCPViewerMCPHTTPServer.stateDidChangeNotification, category: "mcp") {
            AppDelegate.describe(TCPViewerMCPHTTPServer.shared.state, enabled: nil)
        }
    }

    // One line per notification name, written only when it reads differently from the last one.
    private func observe(_ name: Notification.Name, category: String, describe: @escaping () -> String) {
        observers.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let line = describe()
            guard self.lastLines[name.rawValue] != line else { return }
            self.lastLines[name.rawValue] = line
            self.log.info(category, line)
        })
    }
}
