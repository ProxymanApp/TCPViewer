//
//  TCPViewerLicenseView.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 4/5/26.
//

import AppKit
import SwiftUI

enum TCPViewerLicensePresentationMode {
    case license
    case paywall
}

struct TCPViewerLicenseView: View {
    fileprivate struct Feature: Identifiable {
        let id = UUID()
        let systemImage: String
        let title: String
        let detail: String
    }

    private let licenseService: TCPViewerLicenseService
    private let presentationMode: TCPViewerLicensePresentationMode
    private let onDismiss: () -> Void
    private let features: [Feature] = [
        Feature(systemImage: "antenna.radiowaves.left.and.right", title: "Live Packet Capture", detail: "Capture TCP and UDP traffic from supported local interfaces."),
        Feature(systemImage: "doc.on.doc", title: "pcap and pcapng Workflows", detail: "Open, save, and export packet captures for repeatable analysis."),
        Feature(systemImage: "list.bullet.rectangle.portrait", title: "Packet Inspection", detail: "Browse decoded packet details, bytes, and protocol fields."),
        Feature(systemImage: "magnifyingglass.circle", title: "libwireshark Protocol Details", detail: "Packet dissection is built on libwireshark, providing detailed fields across supported protocols."),
        Feature(systemImage: "line.3.horizontal.decrease.circle", title: "Focused Filtering", detail: "Use capture and packet workflows built for TCP/UDP investigation."),
        Feature(systemImage: "sparkles", title: "TCP Viewer MCP", detail: "Connect Codex or another MCP client to query packets and control captures."),
    ]

    @State private var status: TCPViewerLicenseStatus
    @State private var statusObserver: NSObjectProtocol?
    @State private var isActivating = false
    @State private var isRevoking = false
    @State private var isShowingRemoveLicenseConfirmation = false

    init(
        licenseService: TCPViewerLicenseService,
        presentationMode: TCPViewerLicensePresentationMode = .license,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.licenseService = licenseService
        self.presentationMode = presentationMode
        self.onDismiss = onDismiss
        self._status = State(initialValue: licenseService.status)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close")
                .help("Close")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 16)
            .padding(.horizontal, 18)

            GeometryReader { geometry in
                ScrollView {
                    content(minColumnHeight: max(0, geometry.size.height - 34))
                }
            }
        }
        .frame(minWidth: 900, minHeight: 720)
        .background(.regularMaterial)
        .onAppear(perform: startObservingStatus)
        .onDisappear(perform: stopObservingStatus)
        .alert("Remove License?", isPresented: $isShowingRemoveLicenseConfirmation) {
            Button("Remove License", role: .destructive) {
                revokeLicense()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("TCP Viewer PRO will be deactivated on this Mac, and its seat will become available for another device.")
        }
    }

    private func content(minColumnHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 28) {
                header
                licenseState
                if !status.isAuthorized {
                    primaryActionArea
                }
                Spacer(minLength: 0)
                licenseManagementArea
            }
            .frame(minWidth: 280, maxWidth: 330, minHeight: minColumnHeight, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 16) {
                Text("Included with TCP Viewer")
                    .font(.system(size: 24, weight: .semibold))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    ForEach(features) { feature in
                        FeatureTile(feature: feature)
                    }
                }

                planComparison
                featureChecklist
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 30)
        .padding(.top, 4)
        .padding(.bottom, 30)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(headerTitle)
                    .font(.system(size: 38, weight: .bold))
                Text("PRO")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .foregroundStyle(.black)
                    .background(Color.yellow)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }

            Text(headerSubtitle)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var licenseState: some View {
        switch status {
        case .authorized(let license):
            LicenseInfoPanel(license: license)
        case .unauthorized(let error):
            VStack(alignment: .leading, spacing: 5) {
                Text(error == .invalidLicense ? unauthorizedTitle : "License needs attention")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(error == .invalidLicense ? unauthorizedMessage : (error.errorDescription ?? unauthorizedMessage))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                recoveryActions(for: error)
                    .padding(.top, 6)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder
    private func recoveryActions(for error: TCPViewerLicenseError) -> some View {
        switch error {
        case .outOfSeats:
            HStack {
                Button("License Manager") { TCPViewerLicenseWebsiteService.open(.licenseManager) }
                Button("Add Seats") { TCPViewerLicenseWebsiteService.open(.addSeats) }
            }
        case .renewalRequired, .expired:
            HStack {
                Button("Renew License") { TCPViewerLicenseWebsiteService.open(.renewLicense) }
                Button("Retry Verification") { licenseService.refreshLicense() }
            }
        case .deviceRevoked:
            Button("Activate License") { showActivationAlert() }
        case .licenseDisabled, .invalidLicense:
            Button("Contact Support") { TCPViewerLicenseWebsiteService.open(.support) }
        case .appUpdateRequired:
            Button("Update TCP Viewer") { TCPViewerLicenseWebsiteService.open(.updateApp) }
        default:
            Button("Retry Verification") { licenseService.refreshLicense() }
        }
    }

    private var primaryActionArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    TCPViewerLicenseWebsiteService.open(.buyLicense)
                } label: {
                    Label(purchaseButtonTitle, systemImage: "cart")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showActivationAlert()
                } label: {
                    Label("Activate", systemImage: "key")
                }
                .disabled(isActivating)
            }

            if isPaywallMode {
                Text("Already purchased? Activate your license key to unlock PRO on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }

            if isActivating {
                operationProgressRow("Activating license...")
            }
        }
    }

    @ViewBuilder
    private var licenseManagementArea: some View {
        if !isPaywallMode {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        isShowingRemoveLicenseConfirmation = true
                    } label: {
                        Label("Remove License", systemImage: "trash")
                    }
                    .disabled(!status.isAuthorized || isRevoking)

                    Button {
                        TCPViewerLicenseWebsiteService.open(.licenseManager)
                    } label: {
                        Label("License Manager", systemImage: "person.2.badge.key")
                    }
                }

                if let license = status.license, license.licenseType == .teamLicense {
                    HStack {
                        Button("Renew License") { TCPViewerLicenseWebsiteService.open(.renewLicense) }
                        Button("Add Seats") { TCPViewerLicenseWebsiteService.open(.addSeats) }
                    }
                }
                Text("Find, transfer, or revoke devices from License Manager.")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)

                if isRevoking {
                    operationProgressRow("Removing license...")
                }
            }
        }
    }

    private func operationProgressRow(_ title: String) -> some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var isPaywallMode: Bool {
        presentationMode == .paywall && !status.isAuthorized
    }

    private var headerTitle: String {
        isPaywallMode ? "Upgrade to TCP Viewer" : "TCP Viewer"
    }

    private var headerSubtitle: String {
        if isPaywallMode {
            return "Unlock unlimited Diff items, multiple tabs, Split View, and MCP tool calls."
        }

        return "Native packet capture and inspection for focused TCP/UDP workflows."
    }

    private var unauthorizedTitle: String {
        "You're using the free version."
    }

    private var unauthorizedMessage: String {
        if isPaywallMode {
            return "Upgrade to TCP Viewer PRO or activate an existing license to unlock all PRO features."
        }

        return "Activate TCP Viewer PRO to register this Mac with your license."
    }

    private var purchaseButtonTitle: String {
        isPaywallMode ? "Upgrade Now" : "Buy License"
    }

    private var planComparison: some View {
        VStack(spacing: 10) {
            comparisonRow("Compare plans", free: "Free", pro: "PRO")
                .font(.system(size: 13, weight: .semibold))
            Divider()
            comparisonRow("Diff pool", free: "\(DiffPoolModel.freeEntryLimit) items", pro: "Unlimited")
            comparisonRow("Tabs", free: "1", pro: "Unlimited")
            comparisonRow("Split View", free: "—", pro: "✓")
            comparisonRow("MCP tool calls", free: "\(TCPViewerMCPFreeCallAllowance.defaultLimit)", pro: "Unlimited")
        }
        .font(.system(size: 13))
        .padding(14)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func comparisonRow(_ title: String, free: String, pro: String) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(free).frame(width: 70)
            Text(pro).frame(width: 80)
        }
    }

    private var featureChecklist: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChecklistRow(title: "Perpetual licenses for individuals and teams")
            ChecklistRow(title: "One year or lifetime updates, depending on your plan")
            ChecklistRow(title: "Manage active Macs through License Manager")
            ChecklistLinkRow(
                title: "Open source on GitHub: ProxymanApp/TCPViewer",
                destination: URL(string: "https://github.com/ProxymanApp/TCPViewer")!
            )
        }
        .font(.system(size: 13, weight: .medium))
    }

    private func showActivationAlert() {
        let alert = NSAlert()
        alert.messageText = "Activate License"
        alert.informativeText = "Enter your TCP Viewer license key to activate this Mac."
        alert.alertStyle = .informational

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 390, height: 24))
        input.placeholderString = "TCPV-XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"
        alert.accessoryView = input
        alert.addButton(withTitle: "Activate")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = input

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        let licenseKey = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !licenseKey.isEmpty else {
            showErrorAlert(message: "Please enter a license key.")
            return
        }

        activateLicense(licenseKey)
    }

    private func activateLicense(_ licenseKey: String) {
        isActivating = true
        licenseService.activate(licenseKey: licenseKey) { result in
            DispatchQueue.main.async {
                isActivating = false
                status = licenseService.status

                switch result {
                case .authorized:
                    showSuccessAlert()
                case .unauthorized(let error):
                    status = .unauthorized(error)
                    handleActivationError(error)
                }
            }
        }
    }

    private func revokeLicense() {
        isRevoking = true
        licenseService.revokeCurrentDevice { result in
            DispatchQueue.main.async {
                isRevoking = false
                status = licenseService.status
                if case .failure(let error) = result {
                    showErrorAlert(
                        title: "Could Not Remove License",
                        message: "TCP Viewer could not remove this Mac from License Manager. \(error.errorDescription ?? error.localizedDescription)"
                    )
                }
            }
        }
    }

    private func handleActivationError(_ error: TCPViewerLicenseError) {
        switch error {
        case .outOfSeats:
            let alert = NSAlert()
            alert.messageText = "No seats available"
            alert.informativeText = error.errorDescription ?? "All seats are occupied."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "License Manager")
            alert.addButton(withTitle: "Add Seats")
            alert.addButton(withTitle: "Later")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn { TCPViewerLicenseWebsiteService.open(.licenseManager) }
            if response == .alertSecondButtonReturn { TCPViewerLicenseWebsiteService.open(.addSeats) }
        case .expired, .renewalRequired:
            let alert = NSAlert()
            alert.messageText = "This Build Is Not Covered"
            alert.informativeText = error.errorDescription ?? "Please renew your TCP Viewer license."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Renew License")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                TCPViewerLicenseWebsiteService.open(.renewLicense)
            }
        default:
            showErrorAlert(message: error.errorDescription ?? error.localizedDescription)
        }
    }

    private func showSuccessAlert() {
        let alert = NSAlert()
        alert.messageText = "License Activated"
        alert.informativeText = "TCP Viewer PRO is active on this Mac."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showErrorAlert(title: String = "License Activation Failed", message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func startObservingStatus() {
        status = licenseService.status
        guard statusObserver == nil else {
            return
        }

        statusObserver = NotificationCenter.default.addObserver(
            forName: TCPViewerLicenseService.statusDidChangeNotification,
            object: nil,
            queue: .main
        ) { notification in
            if let updatedStatus = notification.object as? TCPViewerLicenseStatus {
                status = updatedStatus
            } else {
                status = licenseService.status
            }
        }
    }

    private func stopObservingStatus() {
        guard let statusObserver else {
            return
        }

        NotificationCenter.default.removeObserver(statusObserver)
        self.statusObserver = nil
    }
}

private struct LicenseInfoPanel: View {
    let license: TCPViewerLicense

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                Text("Registered to \(license.email)")
                    .font(.headline)
            }

            if license.licenseType == .teamLicense {
                Text("Team License · \(license.usedSeats ?? 0) of \(license.numberOfSeats ?? 0) seats used")
                    .font(.system(size: 13, weight: .medium))
            }
            Text(expiryText)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var expiryText: String {
        license.updateAvailabilityDescription
    }
}

private struct FeatureTile: View {
    let feature: TCPViewerLicenseView.Feature
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Image(systemName: feature.systemImage)
                .font(.system(size: 27, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34, alignment: .leading)

            Text(feature.title)
                .font(.system(size: 15, weight: .semibold))

            Text(feature.detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(.thinMaterial)
                .overlay(Color.accentColor.opacity(isHovered ? 0.08 : 0))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor.opacity(isHovered ? 0.35 : 0), lineWidth: 1)
        }
        .shadow(color: .black.opacity(isHovered ? 0.16 : 0), radius: isHovered ? 10 : 0, y: 4)
        .offset(y: isHovered ? -2 : 0)
        .animation(.easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

private struct ChecklistRow: View {
    let title: String

    var body: some View {
        ChecklistRowContent(title: title, isLink: false)
    }
}

private struct ChecklistLinkRow: View {
    let title: String
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            ChecklistRowContent(title: title, isLink: true)
        }
        .buttonStyle(.plain)
        .help(destination.absoluteString)
    }
}

private struct ChecklistRowContent: View {
    let title: String
    let isLink: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .imageScale(.small)

            if isLink {
                Text(title)
                    .foregroundStyle(Color.accentColor)
            } else {
                Text(title)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
