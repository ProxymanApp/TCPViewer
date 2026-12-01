//
//  TCPViewerSettingsNavigation.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit

/// Sidebar groups, in display order.
enum TCPViewerSettingsSection: CaseIterable {
    case app
    case capture
    case integrations
    case proxyman

    var title: String {
        switch self {
        case .app: "App"
        case .capture: "Capture"
        case .integrations: "Integrations"
        case .proxyman: "Proxyman"
        }
    }
}

/// One Settings pane, listed in the sidebar under its section.
enum TCPViewerSettingsPane: String, CaseIterable {
    case appearance
    case privacy
    case helperTool
    case tlsDecryption
    case mcp
    case moreApps

    var title: String {
        switch self {
        case .appearance: "Appearance"
        case .privacy: "Privacy"
        case .helperTool: "Helper Tool"
        case .tlsDecryption: "TLS Decryption"
        case .mcp: "MCP"
        case .moreApps: "More Apps"
        }
    }

    var symbolName: String {
        switch self {
        case .appearance: "paintbrush.pointed.fill"
        case .privacy: "hand.raised.fill"
        case .helperTool: "wrench.and.screwdriver.fill"
        case .tlsDecryption: "lock.open.fill"
        case .mcp: "cpu"
        case .moreApps: "square.grid.2x2.fill"
        }
    }

    var tintColor: NSColor {
        switch self {
        case .appearance: .systemIndigo
        case .privacy: .systemBlue
        case .helperTool: .systemGray
        case .tlsDecryption: .systemGreen
        case .mcp: .systemOrange
        case .moreApps: .systemTeal
        }
    }

    var section: TCPViewerSettingsSection {
        switch self {
        case .appearance, .privacy: .app
        case .helperTool, .tlsDecryption: .capture
        case .mcp: .integrations
        case .moreApps: .proxyman
        }
    }

    /// Words the sidebar search matches besides the title, mostly the labels shown inside the pane.
    var keywords: [String] {
        switch self {
        case .appearance:
            ["Theme", "System", "Light", "Dark", "Font", "Font Size", "Monospaced", "Packet Text", "Preview",
             "Restore Defaults"]
        case .privacy:
            ["Analytics", "Usage Data", "Crash Report", "Crashes", "Sentry", "Privacy Policy", "Data"]
        case .helperTool:
            ["Install", "Uninstall", "Repair", "Relaunch", "Root", "Permissions", "BPF", "/dev/bpf", "Live Capture",
             "System Settings", "Approval", "Open Helper Path"]
        case .tlsDecryption:
            ["TLS", "SSL", "HTTPS", "QUIC", "DTLS", "Decrypt", "Key Log", "SSLKEYLOGFILE", "Proxyman", "Chrome",
             "Firefox", "curl", "Certificate"]
        case .mcp:
            ["Model Context Protocol", "Server", "AI", "Agents", "Claude Code", "Codex", "Manual", "Configuration",
             "Redact", "Sensitive Data", "Privacy", "Copy", "PRO"]
        case .moreApps:
            ["Proxyman", "Device MCP", "TinyShield", "Tiny Shield", "Apps", "Platforms", "iOS", "Android", "Windows",
             "Linux", "Website"]
        }
    }

    func matches(_ query: String) -> Bool {
        let query = TCPViewerSettingsSearch.normalized(query)
        return query.isEmpty || ([title] + keywords).contains { TCPViewerSettingsSearch.contains(query, in: $0) }
    }
}

/// Case- and diacritic-insensitive matching shared by the sidebar filter and the highlighted pane text.
enum TCPViewerSettingsSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func contains(_ query: String, in text: String) -> Bool {
        let query = normalized(query)
        return !query.isEmpty && text.range(of: query, options: options) != nil
    }

    // Every non-overlapping occurrence of `query` in `text`, in order; empty when the query is blank.
    static func matchRanges(of query: String, in text: String) -> [Range<String.Index>] {
        let query = normalized(query)
        guard !query.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        var searchRange = text.startIndex..<text.endIndex
        while let match = text.range(of: query, options: options, range: searchRange), !match.isEmpty {
            ranges.append(match)
            searchRange = match.upperBound..<text.endIndex
        }
        return ranges
    }
}

/// Browser-style history: choosing a pane after going back drops the forward branch.
struct TCPViewerSettingsHistory {
    private var panes: [TCPViewerSettingsPane] = []
    private var index = -1

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < panes.count - 1 }

    mutating func visit(_ pane: TCPViewerSettingsPane) {
        if panes.indices.contains(index), panes[index] == pane { return }
        panes.removeSubrange((index + 1)...)
        panes.append(pane)
        index = panes.count - 1
    }

    mutating func back() -> TCPViewerSettingsPane? {
        guard canGoBack else { return nil }
        index -= 1
        return panes[index]
    }

    mutating func forward() -> TCPViewerSettingsPane? {
        guard canGoForward else { return nil }
        index += 1
        return panes[index]
    }
}

/// One sidebar row: a section header or a selectable pane.
enum TCPViewerSettingsSidebarRow: Equatable {
    case section(TCPViewerSettingsSection)
    case pane(TCPViewerSettingsPane)
}

/// Settings window state: the search query, the selected pane, and back/forward history.
struct TCPViewerSettingsNavigation {
    private(set) var query = ""
    private(set) var selectedPane: TCPViewerSettingsPane
    private var history = TCPViewerSettingsHistory()

    init(selectedPane: TCPViewerSettingsPane = .appearance) {
        self.selectedPane = selectedPane
        history.visit(selectedPane)
    }

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    /// Panes that match the query, in sidebar order.
    var results: [TCPViewerSettingsPane] {
        TCPViewerSettingsSection.allCases.flatMap { section in
            TCPViewerSettingsPane.allCases.filter { $0.section == section && $0.matches(query) }
        }
    }

    /// Section headers followed by their matching panes; sections without a match are left out.
    var sidebarRows: [TCPViewerSettingsSidebarRow] {
        let results = results
        return TCPViewerSettingsSection.allCases.flatMap { section -> [TCPViewerSettingsSidebarRow] in
            let panes = results.filter { $0.section == section }
            return panes.isEmpty ? [] : [.section(section)] + panes.map { .pane($0) }
        }
    }

    // Filter the sidebar; when the selected pane drops out, move to the first match so the detail follows the search.
    mutating func updateQuery(_ newQuery: String) {
        query = newQuery
        let results = results
        if let first = results.first, !results.contains(selectedPane) {
            visit(first)
        }
    }

    /// The user picked a pane in the sidebar.
    mutating func select(_ pane: TCPViewerSettingsPane) {
        visit(pane)
    }

    /// Opened from elsewhere (a menu, a capture window): clear the search so the pane is listed.
    mutating func show(_ pane: TCPViewerSettingsPane) {
        query = ""
        visit(pane)
    }

    mutating func goBack() {
        guard let pane = history.back() else { return }
        query = ""
        selectedPane = pane
    }

    mutating func goForward() {
        guard let pane = history.forward() else { return }
        query = ""
        selectedPane = pane
    }

    private mutating func visit(_ pane: TCPViewerSettingsPane) {
        selectedPane = pane
        history.visit(pane)
    }
}
