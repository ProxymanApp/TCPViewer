//
//  TCPViewerSettingsWindowController.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 25/4/26.
//

import AppKit
import SwiftUI

/// TCP Viewer › Settings…: a searchable sidebar of grouped panes with back/forward history.
final class TCPViewerSettingsWindowController: NSWindowController {
    private static let frameAutosaveName = "TCPViewer.SettingsSidebarWindow"
    private static let historyItemIdentifier = NSToolbarItem.Identifier("TCPViewer.Settings.History")

    private var navigation = TCPViewerSettingsNavigation()
    private let splitViewController = TCPViewerSettingsSplitViewController()
    private let sidebar = TCPViewerSettingsSidebarViewController()
    private let detail: TCPViewerSettingsDetailViewController
    private let historyControl = NSSegmentedControl()

    // Build the split view, the toolbar and the first render; panes are created when first shown.
    init(
        configuration: AppConfiguration,
        networkHelperToolManager: any TCPViewerNetworkHelperToolManaging
    ) {
        detail = TCPViewerSettingsDetailViewController { pane in
            Self.makePaneView(pane, configuration: configuration, networkHelperToolManager: networkHelperToolManager)
        }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 280
        sidebarItem.canCollapse = false
        splitViewController.addSplitViewItem(sidebarItem)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 520
        splitViewController.addSplitViewItem(detailItem)

        let window = NSWindow(contentViewController: splitViewController)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 880, height: 640))
        window.contentMinSize = NSSize(width: 760, height: 480)

        super.init(window: window)
        sidebar.delegate = self
        setupToolbar(in: window)
        render()
        window.initialFirstResponder = sidebar.initialFirstResponder
        TCPViewerUI.restoreWindowFrameOrCenter(window, autosaveName: Self.frameAutosaveName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Bring a pane forward, e.g. TLS when the user asks to add a key log from a capture window.
    func select(_ pane: TCPViewerSettingsPane) {
        navigation.show(pane)
        render()
    }

    // MARK: Menu actions
    // The main menu's View › Back/Forward and Edit › Filter items reach Settings through the responder chain,
    // so their shortcuts (⌘[, ⌘], ⌘F) follow the user's keyboard layout and ignore Caps Lock.

    // View › Back (⌘[).
    @IBAction func navigateBackInTabHistory(_ sender: Any?) {
        navigation.goBack()
        render()
    }

    // View › Forward (⌘]).
    @IBAction func navigateForwardInTabHistory(_ sender: Any?) {
        navigation.goForward()
        render()
    }

    // Edit › Filter (⌘F) focuses the Settings search, as it focuses the packet filter in capture windows.
    @IBAction func focusStructuredFilter(_ sender: Any?) {
        sidebar.focusSearchField()
    }

    // MARK: Rendering

    // Build a pane's SwiftUI content once; the detail controller keeps it for the window's lifetime.
    private static func makePaneView(
        _ pane: TCPViewerSettingsPane,
        configuration: AppConfiguration,
        networkHelperToolManager: any TCPViewerNetworkHelperToolManaging
    ) -> AnyView {
        switch pane {
        case .appearance:
            AnyView(TCPViewerAppearanceSettingsView(configuration: configuration))
        case .privacy:
            AnyView(TCPViewerPrivacySettingsView(configuration: configuration))
        case .helperTool:
            AnyView(TCPViewerHelperToolSettingsView(manager: networkHelperToolManager))
        case .tlsDecryption:
            AnyView(TCPViewerTLSDecryptionSettingsView())
        case .mcp:
            AnyView(TCPViewerMCPSettingsView(configuration: configuration))
        case .moreApps:
            AnyView(TCPViewerMoreAppsSettingsView())
        }
    }

    // Push the navigation state to the sidebar, the detail pane, the title and the history buttons.
    private func render() {
        sidebar.render(.init(
            rows: navigation.sidebarRows,
            selectedPane: navigation.selectedPane,
            query: navigation.query
        ))
        detail.show(navigation.selectedPane, query: navigation.query)
        window?.title = navigation.selectedPane.title
        historyControl.setEnabled(navigation.canGoBack, forSegment: 0)
        historyControl.setEnabled(navigation.canGoForward, forSegment: 1)
    }

    // Back/forward sit at the leading edge of the content area, before the pane title.
    private func setupToolbar(in window: NSWindow) {
        historyControl.segmentCount = 2
        historyControl.trackingMode = .momentary
        historyControl.segmentStyle = .separated
        historyControl.setImage(NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "Back"), forSegment: 0)
        historyControl.setImage(NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: "Forward"), forSegment: 1)
        historyControl.setToolTip("Back (⌘[)", forSegment: 0)
        historyControl.setToolTip("Forward (⌘])", forSegment: 1)
        historyControl.target = self
        historyControl.action = #selector(historyControlClicked(_:))

        let toolbar = NSToolbar(identifier: "TCPViewer.SettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
    }

    // Segment 0 goes back, segment 1 goes forward.
    @objc private func historyControlClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            navigateBackInTabHistory(sender)
        } else {
            navigateForwardInTabHistory(sender)
        }
    }
}

extension TCPViewerSettingsWindowController: NSMenuItemValidation {
    // Enable Back/Forward only when there is somewhere to go; Filter always focuses the search.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(navigateBackInTabHistory(_:)):
            navigation.canGoBack
        case #selector(navigateForwardInTabHistory(_:)):
            navigation.canGoForward
        default:
            true
        }
    }
}

extension TCPViewerSettingsWindowController: TCPViewerSettingsSidebarViewControllerDelegate {
    // The user typed in the sidebar search.
    func settingsSidebar(_ sidebar: TCPViewerSettingsSidebarViewController, didChangeQuery query: String) {
        navigation.updateQuery(query)
        render()
    }

    // The user picked a pane in the sidebar.
    func settingsSidebar(_ sidebar: TCPViewerSettingsSidebarViewController, didSelect pane: TCPViewerSettingsPane) {
        navigation.select(pane)
        render()
    }
}

extension TCPViewerSettingsWindowController: NSToolbarDelegate {
    // The sidebar tracking separator keeps the history buttons over the detail column.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, Self.historyItemIdentifier]
    }

    // Same as the defaults: the Settings toolbar can't be customized.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    // The back/forward control, placed before the window title.
    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.historyItemIdentifier else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.view = historyControl
        item.label = "Back/Forward"
        item.isNavigational = true
        item.autovalidates = false
        return item
    }
}

/// The Settings sidebar always shows: it holds the search and the pane list, and there is no button to bring it back.
private final class TCPViewerSettingsSplitViewController: NSSplitViewController {
    // View › Show Sidebar (⌃⌘S) does nothing in Settings.
    override func toggleSidebar(_ sender: Any?) {}

    // Disable View › Show Sidebar while Settings is the key window.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleSidebar(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }
}

/// Shows one pane at a time. Each pane's hosting controller is made once, so its state survives switching panes.
private final class TCPViewerSettingsDetailViewController: NSViewController {
    private let makeContent: (TCPViewerSettingsPane) -> AnyView
    private var contents: [TCPViewerSettingsPane: AnyView] = [:]
    private var controllers: [TCPViewerSettingsPane: NSHostingController<TCPViewerSettingsPaneHost>] = [:]
    private weak var visibleController: NSViewController?

    // `makeContent` builds a pane's view the first time it is shown.
    init(makeContent: @escaping (TCPViewerSettingsPane) -> AnyView) {
        self.makeContent = makeContent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // A plain container; the visible pane fills it.
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 600))
    }

    // Swap in the pane, then pass it the query; a new root with the same content keeps the pane's SwiftUI state.
    func show(_ pane: TCPViewerSettingsPane, query: String) {
        let content = contents[pane] ?? makeContent(pane)
        contents[pane] = content
        let host = TCPViewerSettingsPaneHost(query: query, content: content)

        let controller: NSHostingController<TCPViewerSettingsPaneHost>
        if let existing = controllers[pane] {
            controller = existing
            controller.rootView = host
        } else {
            controller = NSHostingController(rootView: host)
            // Panes scroll inside the window; they must not size it.
            controller.sizingOptions = []
            controllers[pane] = controller
        }

        guard visibleController !== controller else { return }
        visibleController?.view.removeFromSuperview()
        visibleController?.removeFromParent()
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.width, .height]
        view.addSubview(controller.view)
        visibleController = controller
    }
}
