//
//  TCPViewerSettingsSidebarViewController.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit

protocol TCPViewerSettingsSidebarViewControllerDelegate: AnyObject {
    func settingsSidebar(_ sidebar: TCPViewerSettingsSidebarViewController, didChangeQuery query: String)
    func settingsSidebar(_ sidebar: TCPViewerSettingsSidebarViewController, didSelect pane: TCPViewerSettingsPane)
}

/// Settings sidebar: a search field above the panes, grouped by section, with matches highlighted.
final class TCPViewerSettingsSidebarViewController: NSViewController {
    struct RenderModel: Equatable {
        var rows: [TCPViewerSettingsSidebarRow]
        var selectedPane: TCPViewerSettingsPane
        var query: String
    }

    private static let paneRowHeight: CGFloat = 32
    private static let sectionRowHeight: CGFloat = 26

    weak var delegate: TCPViewerSettingsSidebarViewControllerDelegate?

    private let searchField = NSSearchField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let noResultsLabel = NSTextField(labelWithString: "No Results")
    private var model = RenderModel(rows: [], selectedPane: .appearance, query: "")
    private var isRendering = false

    // Search field on top, the pane list below it, and "No Results" centered over the empty list.
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))
        setupSearchField()
        setupTableView()
        noResultsLabel.textColor = .secondaryLabelColor
        noResultsLabel.translatesAutoresizingMaskIntoConstraints = false
        noResultsLabel.isHidden = true

        view.addSubview(searchField)
        view.addSubview(scrollView)
        view.addSubview(noResultsLabel)
        NSLayoutConstraint.activate([
            // Below the unified titlebar, while the sidebar material still fills it.
            searchField.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            noResultsLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            noResultsLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
    }

    // Apply the latest rows, selection and query; programmatic selection never echoes back to the delegate.
    func render(_ newModel: RenderModel) {
        _ = view
        let rowsChanged = newModel.rows != model.rows || newModel.query != model.query
        model = newModel
        isRendering = true
        defer { isRendering = false }

        if searchField.stringValue != newModel.query {
            searchField.stringValue = newModel.query
        }
        if rowsChanged {
            tableView.reloadData()
        }
        noResultsLabel.isHidden = !newModel.rows.isEmpty
        applySelection()
    }

    // Move the keyboard to the search field and select its text, for ⌘F.
    func focusSearchField() {
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    /// The pane list takes the keyboard first, so arrow keys move between panes; ⌘F reaches the search.
    var initialFirstResponder: NSView {
        _ = view
        return tableView
    }

    // Highlight the selected pane's row, or nothing when the search hides it.
    private func applySelection() {
        if let row = model.rows.firstIndex(of: .pane(model.selectedPane)) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        } else {
            tableView.deselectAll(nil)
        }
    }

    // Search on every keystroke, like Device MCP's sidebar search.
    private func setupSearchField() {
        searchField.placeholderString = "Search (⌘F)"
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(searchFieldChanged(_:))
        searchField.translatesAutoresizingMaskIntoConstraints = false
    }

    // One-column source list: section headers are group rows, panes are the selectable rows.
    private func setupTableView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("settingsPane"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.backgroundColor = .clear
        tableView.focusRingType = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.floatsGroupRows = false
        tableView.delegate = self
        tableView.dataSource = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
    }

    // Forward the typed query; ignore the echo of render() setting the field's text.
    @objc private func searchFieldChanged(_ sender: NSSearchField) {
        guard !isRendering else { return }
        delegate?.settingsSidebar(self, didChangeQuery: sender.stringValue)
    }
}

extension TCPViewerSettingsSidebarViewController: NSTableViewDataSource, NSTableViewDelegate {
    // One row per section header and per visible pane.
    func numberOfRows(in tableView: NSTableView) -> Int {
        model.rows.count
    }

    // Section headers draw as source-list group rows.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .section = model.rows[row] { return true }
        return false
    }

    // Only panes can be selected; section headers can't.
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .pane = model.rows[row] { return true }
        return false
    }

    // Section headers are shorter than pane rows.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .section = model.rows[row] { return Self.sectionRowHeight }
        return Self.paneRowHeight
    }

    // Reuse one cell type per row kind.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch model.rows[row] {
        case .section(let section):
            let identifier = NSUserInterfaceItemIdentifier("settingsSection")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SectionCellView ?? SectionCellView()
            cell.identifier = identifier
            cell.textField?.stringValue = section.title
            return cell
        case .pane(let pane):
            let identifier = NSUserInterfaceItemIdentifier("settingsPaneRow")
            let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? PaneCellView ?? PaneCellView()
            cell.identifier = identifier
            cell.configure(pane: pane, query: model.query)
            return cell
        }
    }

    // Report a pane the user picked; a click on empty space puts the shown pane's highlight back.
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRendering else { return }
        guard model.rows.indices.contains(tableView.selectedRow),
              case .pane(let pane) = model.rows[tableView.selectedRow] else {
            isRendering = true
            applySelection()
            isRendering = false
            return
        }
        delegate?.settingsSidebar(self, didSelect: pane)
    }
}

/// Section header, e.g. "Capture".
private final class SectionCellView: NSTableCellView {
    // A small secondary label pinned to the row's bottom edge.
    init() {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Pane row: colored icon and title, with the search match highlighted.
private final class PaneCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var title = ""
    private var query = ""

    // Icon and title side by side, vertically centered.
    init() {
        super.init(frame: .zero)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // Decorative: VoiceOver reads the title only. NSImageView exposes itself through its cell, so hide both.
        iconView.setAccessibilityElement(false)
        iconView.cell?.setAccessibilityElement(false)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(titleLabel)
        // Not linked as the cell's textField/imageView: the source list restyles those and drops the highlight.
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The selected row turns emphasized; redraw so unmatched text stays readable on the selection color.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTitle() }
    }

    // Show `pane` with the current search highlighted in its title.
    func configure(pane: TCPViewerSettingsPane, query: String) {
        iconView.image = TCPViewerSettingsIconImage.make(symbolName: pane.symbolName, tint: pane.tintColor, size: 22)
        title = pane.title
        self.query = query
        setAccessibilityLabel(pane.title)
        updateTitle()
    }

    // Draw the title with the shared find highlight over the row's own font and text color.
    private func updateTitle() {
        var attributes = AttributeContainer()
        attributes.appKit.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        attributes.appKit.foregroundColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        let highlighted = TCPViewerSettingsSearch.highlighted(title, query: query, attributes: attributes)
        titleLabel.attributedStringValue = (try? NSAttributedString(highlighted, including: \.appKit))
            ?? NSAttributedString(string: title)
    }
}

/// Draws a settings icon: a white SF Symbol on a rounded square of the pane's color, like System Settings.
enum TCPViewerSettingsIconImage {
    // Drawn on demand, so the colors follow the current Light or Dark appearance.
    static func make(symbolName: String, tint: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let radius = size * 0.25
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            let top = tint.blended(withFraction: 0.18, of: .white) ?? tint
            NSGradient(starting: top, ending: tint)?.draw(in: path, angle: -90)

            let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else {
                return true
            }
            let symbolSize = symbol.size
            symbol.draw(in: NSRect(
                x: rect.midX - symbolSize.width / 2,
                y: rect.midY - symbolSize.height / 2,
                width: symbolSize.width,
                height: symbolSize.height
            ))
            return true
        }
    }
}
