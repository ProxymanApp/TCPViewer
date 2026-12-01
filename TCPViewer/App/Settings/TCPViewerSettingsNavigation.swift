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

    /// Words the sidebar search matches besides the title: the labels shown inside the pane, plus a few synonyms.
    var keywords: [String] {
        switch self {
        case .appearance:
            ["Theme", "System", "Light", "Dark", "macOS", "Font", "Font Size", "Monospaced", "Packet Text", "Tables",
             "Payload", "Preview", "Restore Defaults"]
        case .privacy:
            ["Analytics", "Share", "Proxyman", "Usage Data", "Diagnostics", "Anonymous", "Crash Report", "Crashes",
             "Stability", "Personal Information", "Sentry", "Privacy Policy", "Data"]
        case .helperTool:
            ["Helper", "Privileged", "Install", "Uninstall", "Repair", "Relaunch", "Ready", "Unavailable",
             "Needs Approval", "Approval", "System Settings", "Root", "Live Capture Without Root",
             "Capture Permissions", "Permissions", "BPF", "/dev/bpf", "Open Helper Path"]
        case .tlsDecryption:
            ["TLS", "SSL", "HTTPS", "HTTP", "QUIC", "DTLS", "Decrypt", "Key Log", "SSLKEYLOGFILE", "Choose Key Log File",
             "Drop", "Change", "Show in Finder", "Finder", "Decrypt Open Captures Again", "Remove", "Proxyman",
             "Chrome", "Firefox", "curl", "Certificate"]
        case .mcp:
            ["Model Context Protocol", "MCP Server", "Enable MCP Server", "Server", "HTTP", "Localhost", "Port", "AI",
             "Agents", "Claude Code", "Codex", "Manual", "Configuration", "Copy", "Redact", "Sensitive Data", "Privacy",
             "PCAP", "PCAPNG", "Export", "Learn More", "PRO", "Unlock"]
        case .moreApps:
            ["Proxyman", "Device MCP", "TCP Viewer", "TinyShield", "Tiny Shield", "Apps", "Platforms", "macOS", "iOS",
             "Android", "Windows", "Linux", "Download", "App Store", "Google Play", "Open Website", "Website",
             "Installed"]
        }
    }

    // True when the title or a keyword contains the query; a blank query matches every pane.
    func matches(_ query: String) -> Bool {
        let query = TCPViewerSettingsSearch.normalized(query)
        return query.isEmpty || ([title] + keywords).contains { TCPViewerSettingsSearch.contains(query, in: $0) }
    }
}

/// Case- and diacritic-insensitive matching shared by the sidebar filter and the highlighted pane text.
enum TCPViewerSettingsSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    // The query without surrounding spaces; empty means "no search".
    static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Whether `text` contains the query; a blank query never matches.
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
    private(set) var position = -1

    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position < panes.count - 1 }

    // Record `pane` after the current entry, unless it is the current entry already.
    mutating func visit(_ pane: TCPViewerSettingsPane) {
        if panes.indices.contains(position), panes[position] == pane { return }
        panes.removeSubrange((position + 1)...)
        panes.append(pane)
        position = panes.count - 1
    }

    // Forget every entry after `position`, so the next visit lands right after it.
    mutating func truncate(after position: Int) {
        guard panes.indices.contains(position) else { return }
        panes.removeSubrange((position + 1)...)
        self.position = position
    }

    // Step back one entry and return it, or nil at the start.
    mutating func back() -> TCPViewerSettingsPane? {
        guard canGoBack else { return nil }
        position -= 1
        return panes[position]
    }

    // Step forward one entry and return it, or nil at the end.
    mutating func forward() -> TCPViewerSettingsPane? {
        guard canGoForward else { return nil }
        position += 1
        return panes[position]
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
    // History position before the current search first moved the selection; nil when no search is moving it.
    private var searchOrigin: Int?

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
    // Panes a search passes through while typing share one history entry, so Back returns to where the search began.
    mutating func updateQuery(_ newQuery: String) {
        query = newQuery
        let results = results
        if let first = results.first, !results.contains(selectedPane) {
            let origin = searchOrigin ?? history.position
            searchOrigin = origin
            history.truncate(after: origin)
            visit(first)
        }
        if TCPViewerSettingsSearch.normalized(newQuery).isEmpty {
            searchOrigin = nil
        }
    }

    /// The user picked a pane in the sidebar.
    mutating func select(_ pane: TCPViewerSettingsPane) {
        searchOrigin = nil
        visit(pane)
    }

    /// Opened from elsewhere (a menu, a capture window): clear the search so the pane is listed.
    mutating func show(_ pane: TCPViewerSettingsPane) {
        query = ""
        searchOrigin = nil
        visit(pane)
    }

    // Back clears the search, so the pane it lands on is always listed.
    mutating func goBack() {
        guard let pane = history.back() else { return }
        query = ""
        searchOrigin = nil
        selectedPane = pane
    }

    // Forward clears the search, so the pane it lands on is always listed.
    mutating func goForward() {
        guard let pane = history.forward() else { return }
        query = ""
        searchOrigin = nil
        selectedPane = pane
    }

    // Show `pane` and record it in history.
    private mutating func visit(_ pane: TCPViewerSettingsPane) {
        selectedPane = pane
        history.visit(pane)
    }
}
