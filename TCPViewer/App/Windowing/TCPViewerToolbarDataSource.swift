//
//  TCPViewerToolbarDataSource.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 24/4/26.
//

import AppKit
import PcapPlusPlusCore

private enum TCPViewerToolbarItemMetadata: String, CaseIterable {
    case captureSource = "CaptureSource"
    case captureToggle = "CaptureToggle"
    case clearAll = "ClearAll"
    case status = "Status"
    case trial = "Trial"
    case share = "Share"
    case splitView = "SplitView"
    case inspectorBottom = "InspectorBottom"
    case inspector = "Inspector"
    case flexibleSpace

    var identifier: NSToolbarItem.Identifier {
        switch self {
        case .flexibleSpace:
            .flexibleSpace
        default:
            NSToolbarItem.Identifier("TCPViewer.\(rawValue)")
        }
    }
}

private enum TCPViewerToolbarLayout {
    static let trialButtonWidth: CGFloat = 132
}

private enum TCPViewerShareMenuItemIndex {
    static let buttonTitle = 0
    static let exportSession = 1
    static let exportPcap = 2
    static let exportPcapng = 3
}

protocol TCPViewerToolbarDataSourceDelegate: AnyObject {
    func tcpviewerToolbarDataSource(_ dataSource: TCPViewerToolbarDataSource, didSelectInterface identifier: String)
    /// A device was chosen under the interface menu's Devices header: Start will capture it.
    func tcpviewerToolbarDataSource(_ dataSource: TCPViewerToolbarDataSource, didSelectDevice device: PacketSourceDevice)
    func tcpviewerToolbarDataSourceDidToggleCapture(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidRequestClearAllPackets(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidRequestExportSession(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSource(_ dataSource: TCPViewerToolbarDataSource, didRequestExport format: CaptureFileFormat)
    func tcpviewerToolbarDataSourceDidToggleInspector(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidToggleBottomInspector(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidToggleSplitView(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidRequestHelperToolScreen(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidRequestPaywall(_ dataSource: TCPViewerToolbarDataSource)
    func tcpviewerToolbarDataSourceDidRequestCheckForUpdates(_ dataSource: TCPViewerToolbarDataSource)
}

final class TCPViewerToolbarDataSource: NSObject {
    static let splitViewMigrationKey = "TCPViewer.didInstallSplitViewToolbarItem.v1"

    let toolbar: NSToolbar
    weak var delegate: TCPViewerToolbarDataSourceDelegate?

    private let viewModel = TCPViewerToolbarViewModel()
    private let interfacePopup = NSPopUpButton(
        frame: NSRect(
            x: 0,
            y: 0,
            width: TCPViewerInterfacePopupMetrics.minimumWidth,
            height: TCPViewerInterfacePopupMetrics.controlHeight
        ),
        pullsDown: false
    )
    private let captureButton = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30))
    private let clearAllButton = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30))
    private let statusView = TCPViewerToolbarStatusView(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
    private let trialButton = NSButton(
        frame: NSRect(x: 0, y: 0, width: TCPViewerToolbarLayout.trialButtonWidth, height: 30)
    )
    private let sharePopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 42, height: 30), pullsDown: true)
    private let splitViewButton = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30))
    private let inspectorButton = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30))
    private let inspectorBottomButton = NSButton(frame: NSRect(x: 0, y: 0, width: 34, height: 30))
    private var interfacePopupWidthConstraint: NSLayoutConstraint?
    private var isTrialButtonRequired = !TCPViewerLicenseService.shared.isLicenseAuthorized
    private var availableUpdateCount = 0
    private let userDefaults: UserDefaults

    private var allowedItemIdentifiers: [NSToolbarItem.Identifier] {
        var identifiers = TCPViewerToolbarItemMetadata.allCases
            .filter { isTrialButtonRequired || $0 != .trial }
            .map(\.identifier)
        identifiers += [
            .toggleSidebar,
            .sidebarTrackingSeparator,
            .space,
        ]
        return identifiers
    }

    private var defaultItemIdentifiers: [NSToolbarItem.Identifier] {
        var identifiers: [NSToolbarItem.Identifier] = [
            .toggleSidebar,
            .sidebarTrackingSeparator,
            TCPViewerToolbarItemMetadata.captureSource.identifier,
            TCPViewerToolbarItemMetadata.captureToggle.identifier,
            .space,
            TCPViewerToolbarItemMetadata.clearAll.identifier,
            TCPViewerToolbarItemMetadata.flexibleSpace.identifier,
            TCPViewerToolbarItemMetadata.status.identifier,
        ]

        if isTrialButtonRequired {
            identifiers.append(TCPViewerToolbarItemMetadata.trial.identifier)
        }

        identifiers += [
            TCPViewerToolbarItemMetadata.flexibleSpace.identifier,
            TCPViewerToolbarItemMetadata.share.identifier,
            TCPViewerToolbarItemMetadata.splitView.identifier,
            TCPViewerToolbarItemMetadata.inspectorBottom.identifier,
            TCPViewerToolbarItemMetadata.inspector.identifier,
        ]

        return identifiers
    }

    init(userDefaults: UserDefaults = .standard, autosavesConfiguration: Bool = true) {
        self.toolbar = NSToolbar(identifier: "TCPViewer.MainToolbar.v6")
        self.userDefaults = userDefaults
        super.init()
        toolbar.autosavesConfiguration = autosavesConfiguration
        configureToolbar()
        configureToolbarViews()
    }

    // Apply root state to the toolbar controls without leaking toolbar view ownership to the window.
    func render(
        snapshot: NetworkInspectorSnapshot,
        inspectorViewModel: NetworkInspectorViewModel,
        isLicenseAuthorized: Bool,
        isSplitViewVisible: Bool = false
    ) {
        viewModel.render(snapshot: snapshot, viewModel: inspectorViewModel, isLicenseAuthorized: isLicenseAuthorized)
        isTrialButtonRequired = viewModel.showsTrialButton
        renderInterfacePopup()
        renderCaptureButton()
        renderClearAllButton()
        renderTrialButton()
        renderSharePopup()
        renderSplitViewButton(isVisible: isSplitViewVisible)
        renderInspectorButton()
        statusView.render(viewModel: viewModel)
        syncTrialToolbarItem()
    }

    // Update only the status badge because release availability is independent of capture state.
    func setAvailableUpdateCount(_ count: Int) {
        availableUpdateCount = max(0, count)
        statusView.renderUpdateBadge(availableUpdateCount)
    }

    // Add the new default once for saved toolbar layouts, then respect later customization.
    func installSplitViewItemIfNeeded() {
        guard !userDefaults.bool(forKey: Self.splitViewMigrationKey) else { return }
        defer { userDefaults.set(true, forKey: Self.splitViewMigrationKey) }
        let splitIdentifier = TCPViewerToolbarItemMetadata.splitView.identifier
        guard !toolbar.items.contains(where: { $0.itemIdentifier == splitIdentifier }) else { return }
        let inspectorIndex = toolbar.items.firstIndex {
            $0.itemIdentifier == TCPViewerToolbarItemMetadata.inspectorBottom.identifier ||
                $0.itemIdentifier == TCPViewerToolbarItemMetadata.inspector.identifier
        } ?? toolbar.items.count
        toolbar.insertItem(withItemIdentifier: splitIdentifier, at: inspectorIndex)
    }

    private func configureToolbar() {
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.sizeMode = .default
        toolbar.allowsUserCustomization = true

        if #available(macOS 13.0, *) {
            toolbar.centeredItemIdentifiers = Set([TCPViewerToolbarItemMetadata.status.identifier])
        } else {
            toolbar.centeredItemIdentifier = TCPViewerToolbarItemMetadata.status.identifier
        }
    }

    private func configureToolbarViews() {
        constrainDynamicInterfacePopup()
        constrainToolbarView(captureButton, width: 34, height: 30)
        constrainToolbarView(clearAllButton, width: 34, height: 30)
        constrainToolbarView(statusView, width: 360, height: 28)
        constrainToolbarView(trialButton, width: TCPViewerToolbarLayout.trialButtonWidth, height: 30)
        constrainToolbarView(sharePopup, width: 42, height: 30)
        constrainToolbarView(splitViewButton, width: 34, height: 30)
        constrainToolbarView(inspectorButton, width: 34, height: 30)
        constrainToolbarView(inspectorBottomButton, width: 34, height: 30)

        interfacePopup.target = self
        interfacePopup.action = #selector(interfaceChanged(_:))
        TCPViewerInterfacePopupRenderer.configure(interfacePopup)

        captureButton.target = self
        captureButton.action = #selector(captureButtonPressed(_:))
        captureButton.bezelStyle = .texturedRounded
        captureButton.controlSize = .regular
        captureButton.imagePosition = .imageOnly
        captureButton.title = ""
        captureButton.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)

        clearAllButton.target = self
        clearAllButton.action = #selector(clearAllButtonPressed(_:))
        clearAllButton.bezelStyle = .texturedRounded
        clearAllButton.controlSize = .regular
        clearAllButton.image = TCPViewerUI.image("trash")
        clearAllButton.imagePosition = .imageOnly
        clearAllButton.toolTip = "Clear All Packets (⌘K)"

        trialButton.target = self
        trialButton.action = #selector(trialButtonPressed(_:))
        trialButton.bezelStyle = .regularSquare
        trialButton.isBordered = false
        trialButton.wantsLayer = true
        trialButton.layer?.backgroundColor = NSColor.systemYellow.cgColor
        trialButton.layer?.cornerRadius = 15
        trialButton.layer?.masksToBounds = true
        trialButton.font = .systemFont(ofSize: 15, weight: .bold)
        trialButton.image = TCPViewerUI.image("exclamationmark.circle.fill")
        trialButton.imagePosition = .imageLeading
        trialButton.imageHugsTitle = true
        trialButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        trialButton.contentTintColor = .black
        trialButton.toolTip = "Upgrade to TCP Viewer PRO"

        sharePopup.controlSize = .regular
        sharePopup.addItem(withTitle: "")
        sharePopup.item(at: TCPViewerShareMenuItemIndex.buttonTitle)?.image = TCPViewerUI.image("square.and.arrow.up")
        sharePopup.addItem(withTitle: "Export Session")
        sharePopup.addItem(withTitle: "Export as pcap")
        sharePopup.addItem(withTitle: "Export as pcapng")
        sharePopup.imagePosition = .imageOnly
        // The share icon alone says it opens a menu; the pull-down chevron beside it looked cluttered.
        (sharePopup.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        sharePopup.target = self
        sharePopup.action = #selector(shareActionSelected(_:))
        sharePopup.toolTip = "Share"

        splitViewButton.target = self
        splitViewButton.action = #selector(splitViewButtonPressed(_:))
        splitViewButton.setButtonType(.toggle)
        splitViewButton.bezelStyle = .texturedRounded
        splitViewButton.controlSize = .regular
        splitViewButton.image = TCPViewerUI.image("rectangle.split.2x1")
        splitViewButton.imagePosition = .imageOnly
        splitViewButton.title = ""

        inspectorButton.target = self
        inspectorButton.action = #selector(inspectorButtonPressed(_:))
        inspectorButton.setButtonType(.toggle)
        inspectorButton.bezelStyle = .texturedRounded
        inspectorButton.controlSize = .regular
        inspectorButton.image = TCPViewerUI.image("sidebar.trailing")
        inspectorButton.imagePosition = .imageOnly
        inspectorButton.title = ""
        inspectorButton.toolTip = "Toggle Right Inspector"

        inspectorBottomButton.target = self
        inspectorBottomButton.action = #selector(inspectorBottomButtonPressed(_:))
        inspectorBottomButton.setButtonType(.toggle)
        inspectorBottomButton.bezelStyle = .texturedRounded
        inspectorBottomButton.controlSize = .regular
        inspectorBottomButton.image = TCPViewerUI.image("rectangle.bottomthird.inset.filled")
        inspectorBottomButton.imagePosition = .imageOnly
        inspectorBottomButton.title = ""
        inspectorBottomButton.toolTip = "Toggle Bottom Inspector"

        statusView.onOpenHelperToolScreen = { [weak self] in
            guard let self else {
                return
            }

            delegate?.tcpviewerToolbarDataSourceDidRequestHelperToolScreen(self)
        }

        statusView.onCheckForUpdates = { [weak self] in
            guard let self else {
                return
            }

            delegate?.tcpviewerToolbarDataSourceDidRequestCheckForUpdates(self)
        }
    }

    private func constrainToolbarView(_ view: NSView, width: CGFloat, height: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: width),
            view.heightAnchor.constraint(equalToConstant: height),
        ])
    }

    private func constrainDynamicInterfacePopup() {
        interfacePopup.translatesAutoresizingMaskIntoConstraints = false
        let widthConstraint = interfacePopup.widthAnchor.constraint(
            equalToConstant: TCPViewerInterfacePopupMetrics.minimumWidth
        )
        NSLayoutConstraint.activate([
            widthConstraint,
            interfacePopup.heightAnchor.constraint(equalToConstant: TCPViewerInterfacePopupMetrics.controlHeight),
        ])
        interfacePopupWidthConstraint = widthConstraint
    }

    private func renderInterfacePopup() {
        TCPViewerInterfacePopupRenderer.render(
            interfacePopup,
            state: TCPViewerInterfacePopupState(
                interfaces: viewModel.interfaces,
                selectedInterfaceID: viewModel.selectedInterfaceID,
                lastUsedInterfaceIDs: viewModel.lastUsedInterfaceIDs,
                activeInterfaceID: viewModel.activeInterfaceID,
                isCaptureLocked: viewModel.isCaptureLocked,
                devices: viewModel.devices,
                selectedDeviceID: viewModel.selectedDeviceID
            ),
            widthConstraint: interfacePopupWidthConstraint
        )
    }

    private func renderCaptureButton() {
        captureButton.image = TCPViewerUI.image(viewModel.captureButtonImageName)
        captureButton.contentTintColor = viewModel.captureButtonTint
        captureButton.toolTip = viewModel.captureButtonTitle
        captureButton.isEnabled = viewModel.canUseCaptureButton
        captureButton.alphaValue = viewModel.canUseCaptureButton ? 1 : 0.45
    }

    private func renderClearAllButton() {
        clearAllButton.isEnabled = viewModel.canClearAllPackets
        clearAllButton.alphaValue = viewModel.canClearAllPackets ? 1 : 0.45
    }

    private func renderTrialButton() {
        trialButton.title = "TRIAL VERSION"
        trialButton.isHidden = !viewModel.showsTrialButton
    }

    private func renderSharePopup() {
        sharePopup.item(at: TCPViewerShareMenuItemIndex.exportSession)?.isEnabled = viewModel.canExport
        sharePopup.item(at: TCPViewerShareMenuItemIndex.exportPcap)?.isEnabled = viewModel.canExport
        sharePopup.item(at: TCPViewerShareMenuItemIndex.exportPcapng)?.isEnabled = viewModel.canExport
        sharePopup.selectItem(at: TCPViewerShareMenuItemIndex.buttonTitle)
    }

    private func renderInspectorButton() {
        inspectorButton.state = viewModel.isTrailingInspectorVisible ? .on : .off
        inspectorBottomButton.state = viewModel.isBottomInspectorVisible ? .on : .off
        inspectorButton.isEnabled = viewModel.canUseInspector
        inspectorBottomButton.isEnabled = viewModel.canUseInspector
        inspectorButton.alphaValue = viewModel.canUseInspector ? 1 : 0.45
        inspectorBottomButton.alphaValue = viewModel.canUseInspector ? 1 : 0.45
    }

    private func renderSplitViewButton(isVisible: Bool) {
        splitViewButton.state = isVisible ? .on : .off
        splitViewButton.toolTip = isVisible ? "Hide Split View" : "Show Split View"
    }

    private func syncTrialToolbarItem() {
        let trialIdentifier = TCPViewerToolbarItemMetadata.trial.identifier
        let trialItemIndexes = toolbar.items.enumerated()
            .filter { $0.element.itemIdentifier == trialIdentifier }
            .map(\.offset)

        if viewModel.showsTrialButton {
            guard trialItemIndexes.isEmpty else {
                return
            }

            let statusIndex = toolbar.items.firstIndex {
                $0.itemIdentifier == TCPViewerToolbarItemMetadata.status.identifier
            }
            let insertionIndex = statusIndex.map { min($0 + 1, toolbar.items.count) } ?? toolbar.items.count
            toolbar.insertItem(withItemIdentifier: trialIdentifier, at: insertionIndex)
        } else {
            for index in trialItemIndexes.reversed() {
                toolbar.removeItem(at: index)
            }
        }
    }

    @objc private func interfaceChanged(_ sender: Any) {
        // A device row stays selected as the popup's title; it only chooses what Start captures.
        if let device = TCPViewerInterfacePopupRenderer.selectedDevice(from: sender) {
            TCPViewerInterfacePopupRenderer.updateWidth(of: interfacePopup, widthConstraint: interfacePopupWidthConstraint)
            delegate?.tcpviewerToolbarDataSource(self, didSelectDevice: device)
            return
        }
        guard let identifier = TCPViewerInterfacePopupRenderer.selectedInterfaceIdentifier(from: sender) else {
            if !TCPViewerInterfacePopupRenderer.selectInterfaceItem(
                with: viewModel.selectedInterfaceID,
                in: interfacePopup,
                widthConstraint: interfacePopupWidthConstraint
            ) {
                TCPViewerInterfacePopupRenderer.selectFirstInterfaceItem(
                    in: interfacePopup,
                    widthConstraint: interfacePopupWidthConstraint
                )
            }
            TCPViewerInterfacePopupRenderer.updateWidth(of: interfacePopup, widthConstraint: interfacePopupWidthConstraint)
            return
        }

        TCPViewerInterfacePopupRenderer.updateWidth(of: interfacePopup, widthConstraint: interfacePopupWidthConstraint)
        delegate?.tcpviewerToolbarDataSource(self, didSelectInterface: identifier)
    }

    @objc private func captureButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidToggleCapture(self)
    }

    @objc private func clearAllButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidRequestClearAllPackets(self)
    }

    @objc private func trialButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidRequestPaywall(self)
    }

    @objc private func shareActionSelected(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case TCPViewerShareMenuItemIndex.exportSession:
            delegate?.tcpviewerToolbarDataSourceDidRequestExportSession(self)
        case TCPViewerShareMenuItemIndex.exportPcap:
            delegate?.tcpviewerToolbarDataSource(self, didRequestExport: .pcap)
        case TCPViewerShareMenuItemIndex.exportPcapng:
            delegate?.tcpviewerToolbarDataSource(self, didRequestExport: .pcapng)
        default:
            break
        }

        sender.selectItem(at: TCPViewerShareMenuItemIndex.buttonTitle)
    }

    @objc private func inspectorButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidToggleInspector(self)
    }

    @objc private func inspectorBottomButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidToggleBottomInspector(self)
    }

    @objc private func splitViewButtonPressed(_ sender: NSButton) {
        delegate?.tcpviewerToolbarDataSourceDidToggleSplitView(self)
    }
}

extension TCPViewerToolbarDataSource: NSToolbarDelegate {
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        allowedItemIdentifiers
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        defaultItemIdentifiers
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        isTrialButtonRequired ? [TCPViewerToolbarItemMetadata.trial.identifier] : []
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemIdentifier: NSToolbarItem.Identifier,
        canBeInsertedAt index: Int
    ) -> Bool {
        guard itemIdentifier == TCPViewerToolbarItemMetadata.trial.identifier else {
            return true
        }

        return isTrialButtonRequired && index != NSNotFound
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case TCPViewerToolbarItemMetadata.captureSource.identifier:
            item.label = "Interface"
            item.paletteLabel = "Interface"
            item.view = interfacePopup
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.captureToggle.identifier:
            item.label = "Capture"
            item.paletteLabel = "Capture"
            item.view = captureButton
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.clearAll.identifier:
            item.label = "Clear All"
            item.paletteLabel = "Clear All Packets"
            item.view = clearAllButton
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.status.identifier:
            item.label = "Status"
            item.paletteLabel = "Status"
            item.view = statusView
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.trial.identifier:
            guard isTrialButtonRequired else {
                return nil
            }

            item.label = "Trial"
            item.paletteLabel = "Trial Version"
            item.view = trialButton
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.share.identifier:
            item.label = "Share"
            item.paletteLabel = "Share"
            item.view = sharePopup
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.splitView.identifier:
            item.label = "Split View"
            item.paletteLabel = "Toggle Split View"
            item.view = splitViewButton
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.inspector.identifier:
            item.label = "Inspector"
            item.paletteLabel = "Toggle Right Inspector"
            item.view = inspectorButton
            item.visibilityPriority = .high
        case TCPViewerToolbarItemMetadata.inspectorBottom.identifier:
            item.label = "Bottom Inspector"
            item.paletteLabel = "Toggle Bottom Inspector"
            item.view = inspectorBottomButton
            item.visibilityPriority = .high
        default:
            return nil
        }

        return item
    }
}

private final class TCPViewerToolbarViewModel {
    private(set) var selectedInterfaceTitle = "Interface"
    private(set) var interfaces: [CaptureInterfaceSummary] = []
    private(set) var selectedInterfaceID: String?
    private(set) var lastUsedInterfaceIDs: [String] = []
    private(set) var activeInterfaceID: String?
    private(set) var isCaptureLocked = false
    private(set) var devices: [PacketSourceDevice] = []
    private(set) var selectedDeviceID: String?
    private(set) var captureButtonTitle = "Start"
    private(set) var captureButtonImageName = "play.fill"
    private(set) var captureButtonTint = NSColor.systemGreen
    private(set) var canUseCaptureButton = false
    private(set) var canClearAllPackets = false
    private(set) var canSave = false
    private(set) var canSaveAs = false
    private(set) var canExport = false
    private(set) var isInspectorVisible = true
    private(set) var canUseInspector = true
    private(set) var inspectorPlacement: NetworkInspectorPlacement = .trailing
    private(set) var statusText = "TCP Viewer | Idle"
    private(set) var emphasizedText: String?
    private(set) var statusTint = NSColor.secondaryLabelColor
    private(set) var helpText = ""
    private(set) var helperError: TCPViewerToolbarHelperError?
    private(set) var isShowingHelperError = false
    private(set) var bpfCaptureFilter: String?
    private(set) var showsTrialButton = false

    // Build toolbar-only presentation state from the root inspector snapshot.
    func render(snapshot: NetworkInspectorSnapshot, viewModel: NetworkInspectorViewModel, isLicenseAuthorized: Bool) {
        interfaces = snapshot.base.sessionState.interfaceInventory
        selectedInterfaceID = snapshot.base.sessionState.selectedInterfaceID
        lastUsedInterfaceIDs = snapshot.base.sessionState.lastUsedInterfaceIDs
        activeInterfaceID = snapshot.base.sessionState.activeInterfaceID
        selectedInterfaceTitle = viewModel.selectedInterfaceTitle()
        isCaptureLocked = viewModel.isOffline || snapshot.isCaptureLocked
        devices = snapshot.sourceListSnapshot.pluggedDevices
        selectedDeviceID = snapshot.selectedCaptureDevice?.id
        captureButtonTitle = viewModel.captureButtonTitle()
        captureButtonImageName = viewModel.captureButtonSystemImage()
        captureButtonTint = snapshot.base.sessionState.canStop ? .systemRed : .systemGreen
        canUseCaptureButton = !viewModel.isOffline && (snapshot.base.sessionState.canStart || snapshot.base.sessionState.canStop)
        canClearAllPackets = snapshot.totalPacketCount > 0 && !snapshot.base.loadState.canCancel
        canSave = snapshot.base.documentState.canSave
        canSaveAs = snapshot.base.documentState.canSaveAs
        canExport = snapshot.totalPacketCount > 0 && snapshot.base.loadState.progress.phase != .loading
        isInspectorVisible = snapshot.isInspectorVisible
        canUseInspector = !snapshot.workspaceMode.replacesPacketWorkspace
        inspectorPlacement = snapshot.inspectorPlacement
        bpfCaptureFilter = snapshot.base.filterState.normalizedCaptureFilter
        helperError = viewModel.isOffline ? nil : Self.helperError(for: viewModel.networkHelperToolSnapshot)
        isShowingHelperError = helperError != nil
        if let helperError {
            statusText = helperError.title
            emphasizedText = nil
            statusTint = .systemRed
        } else {
            statusText = viewModel.isOffline ? "Offline Capture" : Self.statusText(for: snapshot)
            emphasizedText = Self.emphasizedText(for: snapshot)
            statusTint = viewModel.isOffline ? .systemOrange : Self.tint(for: snapshot)
        }
        showsTrialButton = !isLicenseAuthorized
        helpText = [
            snapshot.base.sessionState.statusMessage,
            "\(snapshot.totalPacketCount) packets",
            "\(snapshot.droppedPacketCount) dropped",
            "\(snapshot.malformedPacketCount) malformed",
        ].joined(separator: " | ")
    }

    var isTrailingInspectorVisible: Bool {
        isInspectorVisible && inspectorPlacement == .trailing
    }

    var isBottomInspectorVisible: Bool {
        isInspectorVisible && inspectorPlacement == .bottom
    }

    private static func tint(for snapshot: NetworkInspectorSnapshot) -> NSColor {
        if snapshot.base.sessionState.phase == .failed || snapshot.base.documentState.phase == .failed {
            return .systemRed
        }

        if snapshot.base.documentState.isPartialResult || snapshot.droppedPacketCount > 0 || snapshot.malformedPacketCount > 0 {
            return .systemOrange
        }

        if [.starting, .running, .paused, .stopping].contains(snapshot.base.sessionState.phase) ||
            [.opening, .loaded, .saving, .saved, .reopening].contains(snapshot.base.documentState.phase) {
            return .systemGreen
        }

        return .secondaryLabelColor
    }

    private static func statusText(for snapshot: NetworkInspectorSnapshot) -> String {
        switch snapshot.base.sessionState.phase {
        case .running:
            return "TCP Viewer | Capturing on"
        case .paused:
            return "TCP Viewer | Paused on"
        case .starting:
            return "TCP Viewer | Starting Capture"
        case .stopping:
            return "TCP Viewer | Stopping Capture"
        case .idle, .ready, .stopped, .failed:
            break
        }

        if snapshot.base.loadState.progress.phase == .loading {
            return "TCP Viewer | Loading"
        }

        if snapshot.base.documentState.phase == .loaded || snapshot.base.documentState.phase == .saved {
            return "TCP Viewer | Viewing"
        }

        if snapshot.base.sessionState.phase == .failed || snapshot.base.documentState.phase == .failed {
            return "TCP Viewer | Attention"
        }

        switch snapshot.base.sessionState.phase {
        case .ready:
            return "TCP Viewer | Ready"
        case .stopped:
            return "TCP Viewer | Stopped"
        case .idle, .starting, .running, .paused, .stopping, .failed:
            return "TCP Viewer | \(snapshot.base.sessionState.phase.rawValue.capitalized)"
        }
    }

    private static func emphasizedText(for snapshot: NetworkInspectorSnapshot) -> String? {
        if [.starting, .running, .paused, .stopping].contains(snapshot.base.sessionState.phase) {
            guard let interface = snapshot.base.sessionState.selectedInterface else {
                return "selected interface"
            }

            // USB devices added to the capture follow this Mac's interface, by the names their sidebar rows use.
            let attached = snapshot.base.sessionState.health.attachedInterfaceIDs
            let names = attached.isEmpty ? [:] : snapshot.sourceListSnapshot.deviceNamesByInterface
            let devices = attached.map { names[$0] ?? $0 }
            return ([interface.friendlyName ?? interface.displayName] + devices).joined(separator: " + ")
        }

        if snapshot.base.loadState.progress.phase == .loading {
            return snapshot.base.loadState.progress.message
        }

        if snapshot.base.documentState.phase == .loaded || snapshot.base.documentState.phase == .saved {
            return snapshot.base.documentState.fileURL?.lastPathComponent ?? "\(snapshot.totalPacketCount) packets"
        }

        if let error = snapshot.base.sessionState.lastError ?? snapshot.base.documentState.lastError {
            return error.message
        }

        return snapshot.base.sessionState.selectedInterface.map { $0.friendlyName ?? $0.displayName }
    }

    private static func helperError(for snapshot: TCPViewerNetworkHelperToolSnapshot) -> TCPViewerToolbarHelperError? {
        let title: String
        switch snapshot.status {
        case .notInstalled:
            title = "Helper Tool Not Installed"
        case .waitingForApproval:
            title = "Helper Tool Needs Approval"
        case .installedNeedsRelaunch:
            title = "Helper Tool Needs Relaunch"
        case .broken:
            title = "Helper Tool Unavailable"
        case .unsupported:
            title = "Helper Tool Unsupported"
        case .ready, .installing:
            return nil
        }

        return TCPViewerToolbarHelperError(
            title: title,
            message: snapshot.message
        )
    }
}

private struct TCPViewerToolbarHelperError {
    let title: String
    let message: String
}

final class TCPViewerBPFFilterPopoverViewController: NSViewController {
    private let titleLabel = TCPViewerUI.label(
        "BPF Capture Filter",
        font: .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    )
    private let explanationLabel = NSTextField(wrappingLabelWithString:
        "Only packets matching this expression are collected during live capture."
    )
    private let expressionScrollView = NSScrollView()
    private let expressionTextView = NSTextView()
    private let agentNoteLabel = TCPViewerUI.label(
        "Updated by MCP agents. This setting is read-only.",
        font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        color: .secondaryLabelColor
    )

    override func loadView() {
        view = TCPViewerDynamicBackgroundView(backgroundColor: .windowBackgroundColor)
        setupLayout()
    }

    // Refresh the read-only expression shown by an already-open popover.
    func render(expression: String) {
        expressionTextView.string = expression
    }

    // Build a compact read-only presentation that still allows copying long filters.
    private func setupLayout() {
        preferredContentSize = NSSize(width: 380, height: 190)

        explanationLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        explanationLabel.textColor = .secondaryLabelColor
        expressionTextView.isEditable = false
        expressionTextView.isSelectable = true
        expressionTextView.isRichText = false
        expressionTextView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        expressionTextView.textColor = .labelColor
        expressionTextView.backgroundColor = .textBackgroundColor
        expressionTextView.textContainerInset = NSSize(width: 7, height: 7)
        expressionTextView.frame = NSRect(x: 0, y: 0, width: 352, height: 88)
        expressionTextView.isVerticallyResizable = true
        expressionTextView.isHorizontallyResizable = false
        expressionTextView.autoresizingMask = [.width]
        expressionTextView.textContainer?.widthTracksTextView = true
        expressionTextView.setAccessibilityLabel("Current BPF capture filter")

        expressionScrollView.borderType = .bezelBorder
        expressionScrollView.hasVerticalScroller = true
        expressionScrollView.drawsBackground = true
        expressionScrollView.documentView = expressionTextView
        expressionScrollView.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            titleLabel,
            explanationLabel,
            expressionScrollView,
            agentNoteLabel,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(5, after: titleLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            explanationLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            expressionScrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            expressionScrollView.heightAnchor.constraint(equalToConstant: 88),
        ])
    }
}

private final class TCPViewerToolbarStatusView: NSView {
    var onOpenHelperToolScreen: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?

    private let dot = NSView()
    private let statusLabel = TCPViewerUI.label("", font: .systemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .medium), color: .labelColor)
    private let emphasizedLabel = TCPViewerUI.label("", font: .systemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .semibold))
    private let bpfFilterButton = NSButton(title: "", target: nil, action: nil)
    private let helperErrorButton = NSButton(title: "Error", target: nil, action: nil)
    private let updateBadgeButton = TCPViewerToolbarUpdateBadgeButton(title: "", target: nil, action: nil)
    private let bpfFilterPopover = NSPopover()
    private let bpfFilterPopoverViewController = TCPViewerBPFFilterPopoverViewController()
    private var helperError: TCPViewerToolbarHelperError?
    private var bpfCaptureFilter: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Refresh the capture status while preserving red text for helper errors.
    func render(viewModel: TCPViewerToolbarViewModel) {
        dot.layer?.backgroundColor = viewModel.statusTint.cgColor
        statusLabel.stringValue = viewModel.statusText
        statusLabel.font = .systemFont(
            ofSize: NSFont.smallSystemFontSize + 1,
            weight: viewModel.isShowingHelperError ? .semibold : .medium
        )
        statusLabel.textColor = viewModel.isShowingHelperError ? .systemRed : .labelColor
        emphasizedLabel.stringValue = viewModel.emphasizedText ?? ""
        emphasizedLabel.isHidden = viewModel.isShowingHelperError || viewModel.emphasizedText == nil
        bpfCaptureFilter = viewModel.bpfCaptureFilter
        bpfFilterButton.isHidden = viewModel.bpfCaptureFilter == nil
        if let bpfCaptureFilter {
            bpfFilterPopoverViewController.render(expression: bpfCaptureFilter)
        } else {
            bpfFilterPopover.close()
        }
        helperError = viewModel.helperError
        helperErrorButton.isHidden = viewModel.helperError == nil
        helperErrorButton.toolTip = viewModel.helperError.map { "\($0.title): \($0.message)" }
        toolTip = viewModel.helpText
    }

    // Render the optional release badge independently from live-capture status updates.
    func renderUpdateBadge(_ count: Int) {
        guard count > 0 else {
            updateBadgeButton.isHidden = true
            return
        }

        updateBadgeButton.attributedTitle = NSAttributedString(
            string: count == 1 ? "New Update" : "\(count) New Updates",
            attributes: [
                .font: updateBadgeButton.font as Any,
                .foregroundColor: NSColor.black,
            ]
        )
        updateBadgeButton.isHidden = false
    }

    private func setupLayout() {
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emphasizedLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        configureBPFFilterButton()
        configureHelperErrorButton()
        configureUpdateBadgeButton()
        let flexibleSpacer = NSView()
        flexibleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        flexibleSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            dot,
            statusLabel,
            emphasizedLabel,
            bpfFilterButton,
            helperErrorButton,
            flexibleSpacer,
            updateBadgeButton,
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.setCustomSpacing(10, after: dot)
        stack.setCustomSpacing(4, after: statusLabel)
        stack.setCustomSpacing(8, after: emphasizedLabel)
        stack.setCustomSpacing(8, after: bpfFilterButton)
        stack.setCustomSpacing(8, after: flexibleSpacer)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: 300),
            heightAnchor.constraint(equalToConstant: 28),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            bpfFilterButton.widthAnchor.constraint(equalToConstant: 20),
            bpfFilterButton.heightAnchor.constraint(equalToConstant: 20),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    // Configure the warning-colored affordance for the MCP-managed BPF setting.
    private func configureBPFFilterButton() {
        bpfFilterButton.target = self
        bpfFilterButton.action = #selector(bpfFilterButtonPressed(_:))
        bpfFilterButton.isBordered = false
        let filterImage = TCPViewerUI.image("line.3.horizontal.decrease.circle.fill")
        filterImage?.isTemplate = true
        bpfFilterButton.image = filterImage
        bpfFilterButton.imagePosition = .imageOnly
        bpfFilterButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        bpfFilterButton.contentTintColor = .systemYellow
        bpfFilterButton.toolTip = "BPF capture filter configured"
        bpfFilterButton.identifier = NSUserInterfaceItemIdentifier("TCPViewer.BPFFilterIndicator")
        bpfFilterButton.setAccessibilityLabel("BPF capture filter configured")
        bpfFilterButton.isHidden = true
        bpfFilterButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        bpfFilterPopover.behavior = .transient
        bpfFilterPopover.animates = true
        bpfFilterPopover.contentViewController = bpfFilterPopoverViewController
    }

    private func configureHelperErrorButton() {
        helperErrorButton.target = self
        helperErrorButton.action = #selector(helperErrorButtonPressed(_:))
        helperErrorButton.bezelStyle = .rounded
        helperErrorButton.controlSize = .small
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        helperErrorButton.font = font
        helperErrorButton.attributedTitle = NSAttributedString(
            string: "Error",
            attributes: [
                .font: font,
                .foregroundColor: NSColor.systemRed,
            ]
        )
        let errorImage = TCPViewerUI.image("exclamationmark.circle.fill")
        errorImage?.isTemplate = true
        helperErrorButton.image = errorImage
        helperErrorButton.imagePosition = .imageLeading
        helperErrorButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        helperErrorButton.contentTintColor = .systemRed
        helperErrorButton.isHidden = true
        helperErrorButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func configureUpdateBadgeButton() {
        updateBadgeButton.target = self
        updateBadgeButton.action = #selector(updateBadgeButtonPressed(_:))
        updateBadgeButton.bezelStyle = .regularSquare
        updateBadgeButton.isBordered = false
        updateBadgeButton.wantsLayer = true
        updateBadgeButton.refreshBackgroundColor()
        updateBadgeButton.layer?.cornerRadius = 11
        updateBadgeButton.layer?.masksToBounds = true
        updateBadgeButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        updateBadgeButton.toolTip = "Check for Updates"
        updateBadgeButton.isHidden = true
        updateBadgeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @objc private func helperErrorButtonPressed(_ sender: NSButton) {
        guard helperError != nil else {
            return
        }

        onOpenHelperToolScreen?()
    }

    // Toggle the read-only BPF details without exposing an edit action.
    @objc private func bpfFilterButtonPressed(_ sender: NSButton) {
        guard let bpfCaptureFilter else {
            return
        }
        if bpfFilterPopover.isShown {
            bpfFilterPopover.close()
        } else {
            bpfFilterPopoverViewController.render(expression: bpfCaptureFilter)
            bpfFilterPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }

    @objc private func updateBadgeButtonPressed(_ sender: NSButton) {
        onCheckForUpdates?()
    }
}

private final class TCPViewerToolbarUpdateBadgeButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private var isPointerInside = false {
        didSet {
            updateBackgroundColor()
        }
    }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: size.width + 16, height: 22)
    }

    // Keep the release badge visibly interactive without changing its compact toolbar layout.
    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }

        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
    }

    func refreshBackgroundColor() {
        updateBackgroundColor()
    }

    private func updateBackgroundColor() {
        layer?.backgroundColor = NSColor(
            white: isPointerInside ? 0.82 : 0.72,
            alpha: 1
        ).cgColor
    }
}
