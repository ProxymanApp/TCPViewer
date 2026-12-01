//
//  TCPViewerSettingsView.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 25/4/26.
//

import AppKit
import SwiftUI

// MARK: - Shared components

extension EnvironmentValues {
    /// The Settings sidebar's search text; pane labels highlight where it matches.
    @Entry var tcpViewerSettingsSearchQuery = ""
}

extension TCPViewerSettingsSearch {
    // `text` with every match of `query` in the yellow find highlight with dark text, readable in Light and Dark.
    // The highlight is set in both the SwiftUI and AppKit scopes, so pane labels and sidebar titles share it.
    static func highlighted(
        _ text: String,
        query: String,
        attributes: AttributeContainer = AttributeContainer()
    ) -> AttributedString {
        var attributed = AttributedString(text, attributes: attributes)
        for range in matchRanges(of: query, in: text) {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else {
                continue
            }
            attributed[lower..<upper].swiftUI.backgroundColor = Color(nsColor: .findHighlightColor)
            attributed[lower..<upper].swiftUI.foregroundColor = Color.black
            attributed[lower..<upper].appKit.backgroundColor = NSColor.findHighlightColor
            attributed[lower..<upper].appKit.foregroundColor = NSColor.black
        }
        return attributed
    }
}

/// Root of every pane's hosting controller: hands the search text down so labels can highlight it.
struct TCPViewerSettingsPaneHost: View {
    let query: String
    let content: AnyView

    var body: some View {
        content.environment(\.tcpViewerSettingsSearchQuery, query)
    }
}

/// A label that highlights the Settings search text, like Find in a document.
struct TCPViewerSettingsText: View {
    @Environment(\.tcpViewerSettingsSearchQuery) private var query
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(TCPViewerSettingsSearch.highlighted(text, query: query))
    }
}

/// Re-reads a pane's values when it appears and whenever AppConfiguration changes elsewhere (CLI, MCP, menus).
private struct AppConfigurationRefresh: ViewModifier {
    let configuration: AppConfiguration
    let refresh: () -> Void

    @State private var observer: NSObjectProtocol?

    // Refresh on appear and observe changes only while the pane is on screen.
    func body(content: Content) -> some View {
        content
            .onAppear {
                refresh()
                guard observer == nil else { return }
                observer = NotificationCenter.default.addObserver(
                    forName: AppConfiguration.didChangeNotification,
                    object: configuration,
                    queue: .main
                ) { _ in
                    refresh()
                }
            }
            .onDisappear {
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                observer = nil
            }
    }
}

private extension View {
    // Keep a pane's @State in step with AppConfiguration; see AppConfigurationRefresh.
    func refreshes(from configuration: AppConfiguration, _ refresh: @escaping () -> Void) -> some View {
        modifier(AppConfigurationRefresh(configuration: configuration, refresh: refresh))
    }
}

/// White symbol on a colored rounded square; the sidebar draws the same image.
struct TCPViewerSettingsIcon: View {
    let symbolName: String
    let tint: NSColor
    var size: CGFloat = 26

    var body: some View {
        Image(nsImage: TCPViewerSettingsIconImage.make(symbolName: symbolName, tint: tint, size: size))
            .accessibilityHidden(true)
    }
}

/// One setting per row: icon, title, optional detail, and its control on the trailing edge.
struct TCPViewerSettingsRow<Accessory: View>: View {
    let symbolName: String
    let tint: NSColor
    let title: String
    var detail: String?
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 10) {
            TCPViewerSettingsIcon(symbolName: symbolName, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                TCPViewerSettingsText(title)
                if let detail {
                    TCPViewerSettingsText(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            HStack(spacing: 8) {
                accessory()
            }
        }
        .padding(.vertical, 4)
    }
}

/// Scrolling, centered column for the panes laid out by hand rather than as a grouped form.
struct TCPViewerSettingsScrollPane<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Privacy

/// Settings › Privacy: anonymous usage analytics and crash reports.
struct TCPViewerPrivacySettingsView: View {
    let configuration: AppConfiguration

    @State private var sharesAnalytics: Bool
    @State private var sharesCrashReports: Bool

    init(configuration: AppConfiguration) {
        self.configuration = configuration
        self._sharesAnalytics = State(initialValue: configuration.sharesAnalytics)
        self._sharesCrashReports = State(initialValue: configuration.sharesCrashReports)
    }

    var body: some View {
        // In a scroll view so the wrapped text never pushes its height onto the window.
        ScrollView {
            Form {
                LabeledContent {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $sharesAnalytics) {
                            TCPViewerSettingsText("Share analytics with Proxyman")
                        }
                        PrivacyDetail("Help improve TCP Viewer by automatically sending anonymous diagnostics and usage data.")
                    }
                } label: {
                    TCPViewerSettingsText("Analytics:")
                }

                LabeledContent {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: $sharesCrashReports) {
                            TCPViewerSettingsText("Share crash report with Proxyman")
                        }
                        PrivacyDetail("Help improve stability by sending an anonymous crash report if TCP Viewer exits unexpectedly. Reports do not contain personal information.")
                        Button {
                            open("https://sentry.io")
                        } label: {
                            HStack(spacing: 4) {
                                TCPViewerSettingsText("Powered by Sentry")
                                Image(systemName: "arrow.up.right.circle")
                            }
                        }
                        .buttonStyle(.link)
                        .foregroundStyle(.primary)
                        .padding(.top, 4)
                    }
                } label: {
                    TCPViewerSettingsText("Crash Report:")
                }

                LabeledContent {
                    Button {
                        open("https://proxyman.io/privacy")
                    } label: {
                        HStack(spacing: 4) {
                            TCPViewerSettingsText("Privacy Policy")
                            Image(systemName: "arrow.up.right")
                        }
                    }
                    .padding(.top, 14)
                } label: {
                    EmptyView()
                }
            }
            .formStyle(.columns)
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: sharesAnalytics) { _, newValue in
            configuration.sharesAnalytics = newValue
        }
        .onChange(of: sharesCrashReports) { _, newValue in
            configuration.sharesCrashReports = newValue
        }
        .refreshes(from: configuration) {
            sharesAnalytics = configuration.sharesAnalytics
            sharesCrashReports = configuration.sharesCrashReports
        }
    }

    // Open an external page in the default browser.
    private func open(_ link: String) {
        guard let url = URL(string: link) else {
            return
        }

        NSWorkspace.shared.open(url)
    }
}

/// The explanation under a privacy setting: secondary, wrapping at a readable width.
private struct PrivacyDetail: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    // Secondary callout text that wraps at a readable width.
    var body: some View {
        TCPViewerSettingsText(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 480, alignment: .leading)
    }
}

// MARK: - Appearance

/// Settings › Appearance: theme, packet font size and family, with a live preview.
struct TCPViewerAppearanceSettingsView: View {
    let configuration: AppConfiguration

    @State private var packetFontSize: Double
    @State private var usesMonospacedPacketFont: Bool
    @State private var appearanceTheme: AppAppearanceTheme

    init(configuration: AppConfiguration) {
        self.configuration = configuration
        self._packetFontSize = State(initialValue: Double(configuration.packetFontSize))
        self._usesMonospacedPacketFont = State(initialValue: configuration.usesMonospacedPacketFont)
        self._appearanceTheme = State(initialValue: configuration.appearanceTheme)
    }

    private var fontSizeRange: ClosedRange<Double> {
        Double(AppConfiguration.minimumPacketFontSize)...Double(AppConfiguration.maximumPacketFontSize)
    }

    var body: some View {
        Form {
            Section {
                TCPViewerSettingsRow(
                    symbolName: "circle.lefthalf.filled",
                    tint: .systemIndigo,
                    title: "Theme",
                    detail: "System follows the current macOS Light or Dark appearance."
                ) {
                    Picker("Theme", selection: $appearanceTheme) {
                        ForEach(AppAppearanceTheme.allCases, id: \.self) { theme in
                            Text(theme.title).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            Section {
                TCPViewerSettingsRow(
                    symbolName: "textformat.size",
                    tint: .systemBlue,
                    title: "Font Size",
                    detail: "Used by packet-oriented text such as tables and payload views."
                ) {
                    Slider(value: $packetFontSize, in: fontSizeRange, step: 1)
                        .frame(width: 140)

                    TextField("Font Size", value: $packetFontSize, format: .number.precision(.fractionLength(0)))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 44)

                    Stepper("Font Size", value: $packetFontSize, in: fontSizeRange, step: 1)
                        .labelsHidden()
                }

                TCPViewerSettingsRow(
                    symbolName: "textformat",
                    tint: .systemGray,
                    title: "Monospaced Font",
                    detail: "Use monospaced font for packet text so columns line up."
                ) {
                    Toggle("Monospaced Font", isOn: $usesMonospacedPacketFont)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            Section {
                Text("GET /packets tcp port 443")
                    .font(.system(size: packetFontSize, design: usesMonospacedPacketFont ? .monospaced : .default))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } header: {
                TCPViewerSettingsText("Preview")
            }

            Section {
                HStack {
                    Spacer()
                    Button {
                        restoreAppearanceDefaults()
                    } label: {
                        Label {
                            TCPViewerSettingsText("Restore Defaults")
                        } icon: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: packetFontSize) { _, newValue in
            configuration.packetFontSize = CGFloat(newValue)
            packetFontSize = Double(configuration.packetFontSize)
        }
        .onChange(of: usesMonospacedPacketFont) { _, newValue in
            configuration.usesMonospacedPacketFont = newValue
        }
        .onChange(of: appearanceTheme) { _, newValue in
            configuration.appearanceTheme = newValue
            configuration.applyAppearance()
        }
        .refreshes(from: configuration) {
            readConfiguration()
        }
    }

    // Copy the saved Appearance values into the controls.
    private func readConfiguration() {
        packetFontSize = Double(configuration.packetFontSize)
        usesMonospacedPacketFont = configuration.usesMonospacedPacketFont
        appearanceTheme = configuration.appearanceTheme
    }

    // Reset only the Appearance settings and apply the default theme right away.
    private func restoreAppearanceDefaults() {
        configuration.resetAppearanceToDefaults()
        readConfiguration()
        configuration.applyAppearance()
    }
}

// MARK: - Helper Tool

/// Settings › Helper Tool: the privileged helper's status, what it does, and install/repair/uninstall.
struct TCPViewerHelperToolSettingsView: View {
    let manager: any TCPViewerNetworkHelperToolManaging

    @State private var snapshot: TCPViewerNetworkHelperToolSnapshot

    init(manager: any TCPViewerNetworkHelperToolManaging) {
        self.manager = manager
        self._snapshot = State(initialValue: manager.snapshot)
    }

    var body: some View {
        Form {
            Section {
                TCPViewerSettingsRow(
                    symbolName: statusImageName,
                    tint: statusTint,
                    title: "Helper Tool",
                    detail: statusDetail
                ) {
                    statusBadge
                }
            }

            Section {
                TCPViewerSettingsRow(
                    symbolName: "dot.radiowaves.left.and.right",
                    tint: .systemBlue,
                    title: "Live Capture Without Root",
                    detail: "Capture live traffic without running TCP Viewer as root."
                ) {}

                TCPViewerSettingsRow(
                    symbolName: "checkmark.shield.fill",
                    tint: .systemGreen,
                    title: "Capture Permissions",
                    detail: "Keep /dev/bpf* capture permissions repaired automatically."
                ) {}
            } header: {
                TCPViewerSettingsText("What the Helper Does")
            }

            Section {
                actionRow
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshStatus()
        }
    }

    private var statusBadge: some View {
        Label(statusBadgeTitle, systemImage: statusBadgeImageName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color(nsColor: statusTint))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(nsColor: statusTint).opacity(0.12), in: Capsule())
            .fixedSize()
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button {
                openHelperToolPath()
            } label: {
                Label {
                    TCPViewerSettingsText("Open Helper Path")
                } icon: {
                    Image(systemName: "folder")
                }
            }

            if canUninstallHelper {
                Button(role: .destructive) {
                    uninstallHelper()
                } label: {
                    Label {
                        TCPViewerSettingsText("Uninstall")
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .disabled(snapshot.status == .installing)
            }

            Spacer()

            primaryAction
        }
        .controlSize(.regular)
    }

    @ViewBuilder
    private var primaryAction: some View {
        switch snapshot.status {
        case .notInstalled, .unsupported:
            Button {
                installHelper()
            } label: {
                Label("Install Helper Tool", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
        case .waitingForApproval:
            Button {
                manager.openSystemSettings()
            } label: {
                Label("Open System Settings", systemImage: "gearshape")
            }
            .buttonStyle(.borderedProminent)
        case .installedNeedsRelaunch:
            Button {
                relaunchTCPViewer()
            } label: {
                Label("Relaunch TCP Viewer", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
        case .broken:
            Button {
                snapshot = manager.repair { snapshot = $0 }
            } label: {
                Label("Repair", systemImage: "wrench.and.screwdriver")
            }
            .buttonStyle(.borderedProminent)
        case .ready:
            EmptyView()
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canUninstallHelper: Bool {
        switch snapshot.status {
        case .waitingForApproval, .installedNeedsRelaunch, .ready, .broken, .unsupported:
            true
        case .notInstalled, .installing:
            false
        }
    }

    private var statusBadgeTitle: String {
        switch snapshot.status {
        case .notInstalled:
            "Not Installed"
        case .waitingForApproval:
            "Needs Approval"
        case .installedNeedsRelaunch:
            "Needs Relaunch"
        case .ready:
            "Ready"
        case .broken:
            "Unavailable"
        case .unsupported:
            "Unsupported"
        case .installing:
            "Installing"
        }
    }

    private var statusDetail: String {
        switch snapshot.status {
        case .notInstalled:
            "Install the helper to let macOS grant TCP Viewer secure packet-capture access."
        case .waitingForApproval:
            "Approve TCP Viewer in System Settings to finish enabling live capture."
        case .installedNeedsRelaunch:
            "Relaunch TCP Viewer so macOS refreshes the helper permissions."
        case .ready:
            "The helper is installed and ready for live capture."
        case .broken:
            "Repair the helper so TCP Viewer can restore capture access."
        case .unsupported:
            "TCP Viewer cannot use the current helper state on this Mac."
        case .installing:
            "Registering the privileged helper with macOS."
        }
    }

    private var statusImageName: String {
        switch snapshot.status {
        case .ready:
            "checkmark.shield.fill"
        case .installedNeedsRelaunch:
            "arrow.triangle.2.circlepath"
        case .notInstalled, .waitingForApproval, .installing:
            "lock.shield.fill"
        case .broken, .unsupported:
            "exclamationmark.shield.fill"
        }
    }

    private var statusBadgeImageName: String {
        switch snapshot.status {
        case .ready:
            "checkmark.circle.fill"
        case .installedNeedsRelaunch:
            "arrow.triangle.2.circlepath"
        case .waitingForApproval, .installing:
            "clock.fill"
        case .notInstalled:
            "exclamationmark.circle.fill"
        case .broken, .unsupported:
            "xmark.circle.fill"
        }
    }

    private var statusTint: NSColor {
        switch snapshot.status {
        case .ready:
            .systemGreen
        case .installedNeedsRelaunch, .waitingForApproval, .installing:
            .systemOrange
        case .notInstalled:
            .controlAccentColor
        case .broken, .unsupported:
            .systemRed
        }
    }

    private func refreshStatus() {
        snapshot = manager.refreshStatus { snapshot = $0 }
    }

    private func installHelper() {
        snapshot = manager.install { snapshot = $0 }
    }

    private func uninstallHelper() {
        snapshot = manager.uninstall { snapshot = $0 }
    }

    private func openHelperToolPath() {
        let helperURL = URL(fileURLWithPath: TCPViewerNetworkHelperConstants.installedHelperToolPath)
        if FileManager.default.fileExists(atPath: helperURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([helperURL])
        } else {
            NSWorkspace.shared.open(helperURL.deletingLastPathComponent())
        }
    }

    private func relaunchTCPViewer() {
        (NSApp.delegate as? AppDelegate)?.relaunchApplication()
    }
}
