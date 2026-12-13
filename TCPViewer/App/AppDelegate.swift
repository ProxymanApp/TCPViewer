//
//  AppDelegate.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 24/4/26.
//

import Cocoa
import PcapPlusPlusCore
import Sparkle

@main
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let networkHelperToolManager = TCPViewerNetworkHelperToolManager()
    let appConfiguration = AppConfiguration()

    private(set) var mainWindowController: TCPViewerWindowController?
    private var diffWindowController: DiffWindowController?
    private lazy var diffPoolModel = DiffPoolModel(defaults: appConfiguration.userDefaults)
    private let diffExternalComparison = DiffExternalComparison()
    // MCP and CLI share the Diff window's pool, so automation and the UI always show the same items.
    private(set) lazy var diffAutomation = DiffPoolAutomation(
        pool: diffPoolModel,
        isLicenseAuthorized: { TCPViewerLicenseService.shared.isLicenseAuthorized },
        isWindowOpen: { [weak self] in self?.diffWindowController != nil },
        openWindow: { [weak self] in self?.openDiffView(nil) }
    )
    private var diffLimitAlert: NSAlert?
    private var aboutWindowController: TCPViewerAboutWindowController?
    private var settingsWindowController: NSWindowController?
    private var licenseWindowController: TCPViewerLicenseWindowController?
    private var updaterController: SPUStandardUpdaterController?
    private let sparkleUpdaterDelegate = TCPViewerSparkleUpdaterDelegate()
    private let updateAvailabilityService = TCPViewerUpdateAvailabilityService()
    private weak var checkForUpdatesMenuItem: NSMenuItem?
    private weak var licenseMenuItem: NSMenuItem?
    private var licenseStatusObserver: NSObjectProtocol?
    private var configurationObserver: NSObjectProtocol?
    private lazy var sentryService = TCPViewerSentryService(configuration: appConfiguration)
    private lazy var factoryResetService = TCPViewerFactoryResetService(helperToolManager: networkHelperToolManager)
    private lazy var cliCoordinator = TCPViewerCLICommandCoordinator(appDelegate: self)
    private let isCLIBackgroundLaunch = ProcessInfo.processInfo.arguments.contains("--tcpviewer-cli-launch")
    private var isHandlingTermination = false
    private var skipsNextQuitConfirmation = false
    private var isShowingRenewalRequiredAlert = false
    private var isVerifyingLicenseAtLaunch = false
    private var didCheckForUpdatesAtLaunch = false
    private var availableUpdateCount = 0
    private var isTerminatingAfterFactoryReset = false
    private let appLogObserver = TCPViewerAppLogObserver()
    private var relaunchesAfterTermination = false
    #if DEBUG
    private var shouldOpenUntitledDocumentAfterIgnoringDebugLaunchFiles = false
    #endif


    func applicationDidFinishLaunching(_ aNotification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // The app log starts each launch with what a bug report needs first; a launch without "quit" ended in a crash.
        let about = TCPViewerAboutInfo.current
        TCPViewerAppLog.shared.startLaunch(header: [
            "TCP Viewer \(about.appVersion) (\(about.buildVersion))\(isCLIBackgroundLaunch ? ", opened by tcpviewer-cli" : "")",
            "macOS \(BugReportSender.osVersion()), \(about.hardwareModel), \(about.architecture)",
        ])
        appLogObserver.start()
        // Wireshark must know the TLS key log before the first capture is dissected.
        TLSDecryptionStore.shared.start()
        // The sidebar lists USB iPhones, iPads and Android devices as soon as they're plugged in.
        IOSDeviceMonitor.shared.start()
        AndroidDeviceMonitor.shared.start()
        cliCoordinator.start()
        sentryService.start()
        appConfiguration.applyAppearance()
        observeLicenseStatusChanges()
        observeConfigurationChanges()
        wireWorkspaceMenus()
        wireDiffMenu()
        wireAboutMenu()
        wirePreferencesMenu()
        wireUpdatesMenu()
        checkForAvailableUpdatesAtLaunch()
        wireClearAllPacketsMenu()
        wireFilterMenu()
        if let toolsMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Tools" })?.submenu {
            toolsMenu.autoenablesItems = false
            toolsMenu.delegate = self
        }
        wireTLSDecryptionMenu()
        wireHelpMenu()
        verifyLicenseAtLaunch()
        updateMCPServerAvailability()
        networkHelperToolManager.refreshStatusForLaunch()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isCLIBackgroundLaunch, self.mainWindowController == nil else { return }
            self.focusWindowController(self.openMainWindow())
        }
        #if DEBUG
        openUntitledDocumentAfterIgnoringDebugLaunchFilesIfNeeded()
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        focusWindowController(openMainWindow())
        return false
    }

    // The app owns one window and its live source; file tabs never create another app runtime.
    @discardableResult
    func openMainWindow(startsWithLiveTab: Bool = true) -> TCPViewerWindowController {
        if let mainWindowController { return mainWindowController }
        let services = TCPViewerServiceRegistry(core: NativeTCPViewerCore(), networkHelperTool: networkHelperToolManager)
        let controller = TCPViewerWindowController(services: services, configuration: appConfiguration,
                                                   startsWithLiveTab: startsWithLiveTab)
        mainWindowController = controller
        controller.closeHandler = { [weak self, weak controller] in
            if self?.mainWindowController === controller { self?.mainWindowController = nil }
        }
        return controller
    }

    @IBAction func openDiffView(_ sender: Any?) {
        presentDiff(layout: PacketTableColumnLayoutStore(defaults: appConfiguration.userDefaults).load())
    }

    private func presentDiff(layout: PacketTableColumnLayout?) {
        if diffWindowController == nil {
            let storyboard = NSStoryboard(name: "Diff", bundle: nil)
            guard let controller = storyboard.instantiateController(withIdentifier: "DiffWindowController") as? DiffWindowController else { return }
            _ = controller.window
            controller.configure(model: diffPoolModel, configuration: appConfiguration, layout: layout)
            if let split = controller.contentViewController as? DiffSplitViewController,
               let content = split.splitViewItems[1].viewController as? DiffContentViewController {
                content.externalComparison = diffExternalComparison
            }
            controller.closeHandler = { [weak self] in self?.diffWindowController = nil }
            diffWindowController = controller
        }
        diffWindowController?.present()
    }

    // Add the table selection, then explain any items the pool limit turned away.
    func addPacketsToDiff(rows: [PacketTableRow], workspace: TCPViewerCaptureWorkspace, layout: PacketTableColumnLayout) {
        let isLicenseAuthorized = TCPViewerLicenseService.shared.isLicenseAuthorized
        let originalCount = diffPoolModel.entries.count
        let rejectedCount = diffPoolModel.add(rows: rows, from: workspace, isLicenseAuthorized: isLicenseAuthorized)
        presentDiff(layout: layout)
        guard rejectedCount > 0, diffLimitAlert == nil else { return }
        let addedCount = diffPoolModel.entries.count - originalCount
        if isLicenseAuthorized { showDiffLimitAlert(Self.makeDiffCapacityAlert(addedCount: addedCount), offersPaywall: false) }
        else if addedCount == 0 { showPaywall(nil) }
        else { showDiffLimitAlert(Self.makeDiffLimitAlert(addedCount: addedCount), offersPaywall: true) }
    }

    // Explain partial additions without interrupting the comparison that was just created.
    static func makeDiffLimitAlert(addedCount: Int) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "The Free version allows \(DiffPoolModel.freeEntryLimit) Diff items"
        let added = addedCount == 1 ? "1 item was added." : "The first \(addedCount) items were added."
        alert.informativeText = "\(added) Upgrade to TCP Viewer PRO or activate an existing license for unlimited items in the Diff pool."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Upgrade to PRO")
        alert.addButton(withTitle: "Not Now")
        return alert
    }

    // Licensed users hit the pool's memory bound rather than a plan limit, so there is nothing to upgrade.
    static func makeDiffCapacityAlert(addedCount: Int) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "The Diff pool holds up to \(DiffPoolModel.maximumEntryCount) items"
        let added = addedCount == 0 ? "No items were added." : addedCount == 1 ? "1 item was added." : "The first \(addedCount) items were added."
        alert.informativeText = "\(added) Delete items from the Diff pool to add more."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        return alert
    }

    // Present the batch result once, then open the paywall after its alert sheet has finished.
    private func showDiffLimitAlert(_ alert: NSAlert, offersPaywall: Bool) {
        guard diffLimitAlert == nil, let window = diffWindowController?.window else { return }
        diffLimitAlert = alert
        alert.beginSheetModal(for: window) { [weak self, weak alert] response in
            guard let self, let alert, self.diffLimitAlert === alert else { return }
            self.diffLimitAlert = nil
            if offersPaywall, response == .alertFirstButtonReturn { self.showPaywall(nil) }
        }
    }

    @IBAction func newWorkspaceTab(_ sender: Any?) {
        if let controller = mainWindowController { controller.newWorkspaceTab(sender); focusWindowController(controller) }
        else { focusWindowController(openMainWindow()) }
    }

    // Keep recent-file routing app-owned while using AppKit's persisted recent URL list.
    private func wireWorkspaceMenus() {
        guard let fileMenu = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return }
        if let recentMenu = fileMenu.items.first(where: { $0.title == "Open Recent" })?.submenu {
            recentMenu.delegate = self
            updateRecentCaptureMenu(recentMenu)
        }
        if let close = fileMenu.items.first(where: { $0.keyEquivalent == "w" }) {
            close.target = self
            close.action = #selector(closeWindowOrTab(_:))
        }
    }

    private func updateRecentCaptureMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs {
            let item = menu.addItem(withTitle: url.lastPathComponent, action: #selector(openRecentCapture(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: #selector(clearRecentCaptures(_:)), keyEquivalent: "")
        clear.target = self
    }

    @objc private func openRecentCapture(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        importCaptureURLs([url])
    }

    @objc private func clearRecentCaptures(_ sender: Any?) { NSDocumentController.shared.clearRecentDocuments(sender) }

    @objc private func closeWindowOrTab(_ sender: Any?) {
        let window = NSApp.keyWindow ?? NSApp.mainWindow
        if let controller = window?.windowController as? TCPViewerWindowController { controller.closeSelectedTab(sender) }
        else { window?.performClose(sender) }
    }

    // Resolve the active capture explicitly so the menu uses its current table selection.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Open Recent" { updateRecentCaptureMenu(menu); return }
        updateFollowStreamMenu(menu, window: NSApp.mainWindow)
        updateDiffMenu(menu, window: NSApp.keyWindow ?? NSApp.mainWindow)
    }

    // Keep menu validation independent of the application focus used to choose the window.
    func updateFollowStreamMenu(_ menu: NSMenu, window: NSWindow?) {
        guard menu.title == "Tools",
              let item = menu.items.first(where: { $0.action == #selector(TCPViewerWindowController.followSelectedStream(_:)) }) else { return }
        let controller = window?.windowController as? TCPViewerWindowController
        item.target = controller
        item.title = "Follow TCP Stream"
        item.isEnabled = controller?.validateMenuItem(item) ?? false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        verifyLicenseIfNeededForForeground()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        #if DEBUG
        let filteredFilenames = TCPViewerDebugLaunchArgumentFilter.filteredDocumentFilenames(filenames)
        guard filteredFilenames.count != filenames.count else {
            importCaptureFiles(filenames, sender: sender)
            return
        }

        if filteredFilenames.isEmpty {
            shouldOpenUntitledDocumentAfterIgnoringDebugLaunchFiles = true
            sender.reply(toOpenOrPrint: .success)
            openUntitledDocumentAfterIgnoringDebugLaunchFilesIfNeeded()
        } else {
            importCaptureFiles(filteredFilenames, sender: sender)
        }
        #else
        importCaptureFiles(filenames, sender: sender)
        #endif
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        // Leave no iPhone capture interfaces (rviN) behind.
        IOSDeviceService.shared.stopAllRemoteInterfaces()
        diffExternalComparison.cleanUp()
        cliCoordinator.stop()
        TCPViewerMCPHTTPServer.shared.stop()
        if let licenseStatusObserver {
            NotificationCenter.default.removeObserver(licenseStatusObserver)
        }
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        TCPViewerAppLog.shared.info("app", relaunchesAfterTermination ? "quit to relaunch" : "quit")
        TCPViewerAppLog.shared.flush()
        // Spawn the waiter only once quitting is final, so a cancelled quit never triggers a surprise relaunch later.
        if relaunchesAfterTermination {
            TCPViewerAppRelauncher.relaunchAfterCurrentProcessExits()
        }
    }

    // Quits and reopens TCP Viewer so a newly installed helper's capture group applies to the new process.
    func relaunchApplication() {
        relaunchesAfterTermination = true
        skipsNextQuitConfirmation = true
        NSApp.terminate(nil)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminatingAfterFactoryReset else {
            return .terminateNow
        }

        guard !isHandlingTermination else {
            return .terminateLater
        }

        guard shouldContinueAfterQuitConfirmation() else {
            return .terminateCancel
        }

        return prepareForTermination(sender)
    }

    @IBAction func openDocument(_ sender: Any?) {
        presentCaptureOpenPanel()
    }

    private func prepareForTermination(_ sender: NSApplication) -> NSApplication.TerminateReply {
        isHandlingTermination = true
        TCPViewerWorkspaceController.prepareAllForApplicationTermination { [weak self] shouldTerminate in
            self?.isHandlingTermination = false
            if shouldTerminate { self?.mainWindowController?.window?.close() } else { self?.relaunchesAfterTermination = false }
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }

        return .terminateLater
    }

    private func importCaptureFiles(_ filenames: [String], sender: NSApplication) {
        guard !filenames.isEmpty else {
            sender.reply(toOpenOrPrint: .success)
            return
        }

        let urls = filenames
            .map { URL(fileURLWithPath: $0) }
            .filter(TCPViewerCaptureFileImportPolicy.isSupportedCaptureFileURL)

        guard !urls.isEmpty else {
            sender.reply(toOpenOrPrint: .failure)
            return
        }

        importCaptureURLs(urls) { success in
            sender.reply(toOpenOrPrint: success ? .success : .failure)
        }
    }

    // Presents the shared capture importer from the app-level File > Open action.
    private func presentCaptureOpenPanel() {
        let panel = NSOpenPanel()
        TCPViewerCaptureFileImportPolicy.configureOpenPanel(panel)
        guard panel.runModal() == .OK else {
            return
        }

        importCaptureURLs(panel.urls)
    }

    // Imports captures into the current TCP Viewer window, creating one only when needed.
    private func importCaptureURLs(
        _ urls: [URL],
        focusesWindow: Bool = true,
        presentsErrors: Bool = true,
        completion: ((Bool) -> Void)? = nil
    ) {
        importCaptureURLsWithResult(
            urls,
            focusesWindow: focusesWindow,
            presentsErrors: presentsErrors
        ) { result in
            completion?(result.error == nil)
        }
    }

    private func importCaptureURLsWithResult(
        _ urls: [URL],
        focusesWindow: Bool,
        presentsErrors: Bool,
        completion: @escaping (TCPViewerCaptureImportResult) -> Void
    ) {
        let supportedURLs = urls.filter(TCPViewerCaptureFileImportPolicy.isSupportedCaptureFileURL)
        guard !supportedURLs.isEmpty else {
            completion(TCPViewerCaptureImportResult(
                importedURLs: [],
                error: TCPViewerCoreError(
                    code: .offlineFileOpenFailed,
                    message: "No supported capture files were selected."
                )
            ))
            return
        }

        let sessionURLs = supportedURLs.filter(TCPViewerCaptureFileImportPolicy.isSessionFileURL)
        guard sessionURLs.isEmpty || (sessionURLs.count == 1 && supportedURLs.count == 1) else {
            if presentsErrors {
                presentInvalidSessionOpenSelectionAlert()
            }
            completion(TCPViewerCaptureImportResult(
                importedURLs: [],
                error: TCPViewerCoreError(
                    code: .offlineFileOpenFailed,
                    message: "Open one TCPViewer session at a time. Sessions cannot be merged with other capture files."
                )
            ))
            return
        }

        let windowController = frontmostTCPViewerWindowController() ?? openMainWindow(startsWithLiveTab: false)
        if focusesWindow { focusWindowController(windowController) }
        windowController.importCaptureURLs(supportedURLs, automaticNewTab: !presentsErrors, completion: completion)
    }

    // CLI commands share the active workspace but never activate TCP Viewer implicitly.
    func cliPrepareWorkspace(creatingTab: Bool) {
        let controller = frontmostTCPViewerWindowController() ?? openMainWindow(startsWithLiveTab: !creatingTab)
        if !creatingTab && controller.tabs.isEmpty { controller.newWorkspaceTab(nil) }
    }

    func cliWorkspaceViewModel() throws -> NetworkInspectorViewModel {
        try frontmostOrNewTCPViewerWindowController().rootViewController.viewModel
    }

    func cliImportCaptureURLs(_ urls: [URL], completion: @escaping (TCPViewerCaptureImportResult) -> Void) {
        importCaptureURLsWithResult(urls, focusesWindow: false, presentsErrors: false, completion: completion)
    }

    func cliRefreshSettings() {
        appConfiguration.applyAppearance()
        updateMCPServerAvailability()
    }

    func cliRevealActiveWindow() {
        guard let controller = frontmostTCPViewerWindowController() else { return }
        focusWindowController(controller)
    }

    private func presentInvalidSessionOpenSelectionAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Open One Session"
        alert.informativeText = "TCPViewer sessions open in offline tabs and cannot be merged with other capture files."
        alert.runModal()
    }

    private func frontmostOrNewTCPViewerWindowController() throws -> TCPViewerWindowController {
        let controller = mainWindowController ?? openMainWindow()
        if controller.tabs.isEmpty { controller.newWorkspaceTab(nil) }
        return controller
    }

    private func frontmostTCPViewerWindowController() -> TCPViewerWindowController? { mainWindowController }

    // Brings the import target window forward so newly imported files are immediately visible.
    private func focusWindowController(_ controller: TCPViewerWindowController) {
        controller.showWindow(nil)
        if controller.window?.isMiniaturized == true {
            controller.window?.deminiaturize(nil)
        }
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    #if DEBUG
    private func openUntitledDocumentAfterIgnoringDebugLaunchFilesIfNeeded() {
        guard shouldOpenUntitledDocumentAfterIgnoringDebugLaunchFiles else {
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.shouldOpenUntitledDocumentAfterIgnoringDebugLaunchFiles else {
                return
            }

            self.shouldOpenUntitledDocumentAfterIgnoringDebugLaunchFiles = false
            guard NSApp.windows.contains(where: { $0.windowController is TCPViewerWindowController }) == false else {
                return
            }

            self.focusWindowController(self.openMainWindow())
        }
    }
    #endif

    private func shouldContinueAfterQuitConfirmation() -> Bool {
        guard !skipsNextQuitConfirmation else {
            skipsNextQuitConfirmation = false
            return true
        }

        guard appConfiguration.confirmsBeforeQuitting else {
            return true
        }

        return presentQuitConfirmationAlert()
    }

    private func presentQuitConfirmationAlert() -> Bool {
        let doNotAskAgainCheckbox = NSButton(
            checkboxWithTitle: "Do not ask again",
            target: nil,
            action: nil
        )
        doNotAskAgainCheckbox.state = .off

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit TCP Viewer?"
        alert.informativeText = "All captured data in the current session will be lost."
        alert.accessoryView = doNotAskAgainCheckbox
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "No")
        alert.buttons[0].hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = "\u{1b}"

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            return false
        }

        if doNotAskAgainCheckbox.state == .on {
            appConfiguration.confirmsBeforeQuitting = false
        }
        return true
    }

    @IBAction func showAbout(_ sender: Any?) {
        // Reuse one About window so repeated menu clicks keep the window stable.
        if let aboutWindowController {
            aboutWindowController.showWindow(sender)
            aboutWindowController.window?.makeKeyAndOrderFront(sender)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let controller = TCPViewerAboutWindowController()
        aboutWindowController = controller
        controller.showWindow(sender)
        NSApp.activate(ignoringOtherApps: true)
    }

    @IBAction func showSettings(_ sender: Any?) {
        showSettings(pane: nil, sender: sender)
    }

    @IBAction func showTLSDecryptionSettings(_ sender: Any?) {
        showSettings(pane: .tlsDecryption, sender: sender)
    }

    private func showSettings(pane: TCPViewerSettingsPane?, sender: Any?) {
        let controller = settingsWindowController as? TCPViewerSettingsWindowController ?? TCPViewerSettingsWindowController(
            configuration: appConfiguration,
            networkHelperToolManager: networkHelperToolManager
        )
        settingsWindowController = controller
        if let pane {
            controller.select(pane)
        }
        controller.showWindow(sender)
        controller.window?.makeKeyAndOrderFront(sender)
    }

    @IBAction func showLicense(_ sender: Any?) {
        presentLicenseSheet(presentationMode: .license, sender: sender)
    }

    @IBAction func showPaywall(_ sender: Any?) {
        presentLicenseSheet(presentationMode: .paywall, sender: sender)
    }

    @IBAction func factoryReset(_ sender: Any?) {
        presentFactoryResetConfirmation()
    }

    @IBAction func openLogFolder(_ sender: Any?) {
        do {
            let logsURL = try TCPViewerUserDataDirectory.shared.createLogsDirectoryIfNeeded()
            guard NSWorkspace.shared.open(logsURL) else {
                throw TCPViewerCoreError(code: .offlineFileOpenFailed, message: "TCP Viewer could not open the log folder.")
            }
        } catch {
            presentOpenLogFolderAlert(error)
        }
    }

    private func presentLicenseSheet(presentationMode: TCPViewerLicensePresentationMode, sender: Any?) {
        TCPViewerLicenseService.shared.refreshLicense()
        // Reuse one sheet owner while allowing Trial and menu actions to open different license modes.
        guard let parentWindow = licenseSheetParentWindow() ?? createLicenseSheetParentWindow() else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        if let controller = licenseWindowController, controller.presentationMode != presentationMode {
            dismissLicenseSheet()
        }

        if let sheetWindow = licenseWindowController?.window {
            if let sheetParent = sheetWindow.sheetParent {
                sheetParent.makeKeyAndOrderFront(sender)
            } else {
                parentWindow.beginSheet(sheetWindow)
            }
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let controller = TCPViewerLicenseWindowController(presentationMode: presentationMode) { [weak self] in
            self?.dismissLicenseSheet()
        }
        licenseWindowController = controller
        if let sheetWindow = controller.window {
            parentWindow.beginSheet(sheetWindow)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func licenseSheetParentWindow() -> NSWindow? {
        // Prefer attaching the license sheet to a normal TCP Viewer document window.
        let mainAppWindows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
            + NSApp.windows.filter { $0.windowController is TCPViewerWindowController }

        return mainAppWindows.first(where: isValidLicenseSheetParent)
            ?? NSApp.windows.first(where: isValidLicenseSheetParent)
    }

    private func createLicenseSheetParentWindow() -> NSWindow? {
        // A sheet needs a parent, so create the default document window when none is open.
        focusWindowController(openMainWindow())
        return licenseSheetParentWindow()
    }

    private func isValidLicenseSheetParent(_ window: NSWindow) -> Bool {
        // Avoid attaching to another sheet or to the license sheet itself.
        window.isVisible
            && window.sheetParent == nil
            && !(window.windowController is TCPViewerLicenseWindowController)
    }

    private func dismissLicenseSheet() {
        // End the sheet attachment when possible, with a close fallback for defensive cleanup.
        guard let sheetWindow = licenseWindowController?.window else {
            licenseWindowController = nil
            return
        }

        if let parentWindow = sheetWindow.sheetParent {
            parentWindow.endSheet(sheetWindow)
        } else {
            sheetWindow.close()
        }
        licenseWindowController = nil
    }

    private func wireAboutMenu() {
        // Replace the storyboard standard About panel with the custom SwiftUI About window.
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else {
            return
        }

        let standardAboutAction = NSSelectorFromString("orderFrontStandardAboutPanel:")
        guard let item = appMenu.items.first(where: { $0.action == standardAboutAction || $0.title.hasPrefix("About ") }) else {
            return
        }

        item.target = self
        item.action = #selector(showAbout(_:))
        item.title = "About TCP Viewer"
    }

    private func wirePreferencesMenu() {
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else {
            return
        }

        for item in appMenu.items where item.keyEquivalent == "," || item.title == "Preferences…" || item.title == "Settings…" {
            item.target = self
            item.action = #selector(showSettings(_:))
            item.title = "Settings…"
        }

        addLicenseMenuItemIfNeeded(to: appMenu)
    }

    private func wireUpdatesMenu() {
        // Sparkle owns validation and presentation once the update menu item is connected.
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu else {
            return
        }

        let item = findOrCreateUpdatesMenuItem(in: appMenu)
        checkForUpdatesMenuItem = item

        guard let updaterController = makeUpdaterControllerIfConfigured() else {
            item.target = nil
            item.action = nil
            item.isEnabled = false
            return
        }

        item.target = updaterController
        item.action = #selector(SPUStandardUpdaterController.checkForUpdates(_:))
        item.isEnabled = true
        checkForUpdatesAtLaunchIfNeeded(using: updaterController)
    }

    private func findOrCreateUpdatesMenuItem(in appMenu: NSMenu) -> NSMenuItem {
        // Keep the standard Sparkle command near About where macOS users expect it.
        if let existingItem = appMenu.items.first(where: { $0.action == #selector(SPUStandardUpdaterController.checkForUpdates(_:)) || $0.title == "Check for Updates…" }) {
            existingItem.title = "Check for Updates…"
            return existingItem
        }

        let item = NSMenuItem(title: "Check for Updates…", action: nil, keyEquivalent: "")
        let insertionIndex = appMenu.items.firstIndex { $0.isSeparatorItem } ?? min(1, appMenu.items.count)
        appMenu.insertItem(item, at: insertionIndex)
        return item
    }

    private func makeUpdaterControllerIfConfigured() -> SPUStandardUpdaterController? {
        // Local debug builds can omit Sparkle env values, while release builds must provide them.
        guard isSparkleConfigured() else {
            return nil
        }

        if let updaterController {
            return updaterController
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: sparkleUpdaterDelegate,
            userDriverDelegate: nil
        )
        updaterController = controller
        return controller
    }

    private func checkForUpdatesAtLaunchIfNeeded(using updaterController: SPUStandardUpdaterController) {
        // Ask Sparkle once per launch so any available update shows its standard release-notes prompt.
        guard !didCheckForUpdatesAtLaunch else {
            return
        }

        didCheckForUpdatesAtLaunch = true
        let updater = updaterController.updater
        guard updater.automaticallyChecksForUpdates else {
            return
        }

        updater.checkForUpdatesInBackground()
    }

    // Check the release count separately so skipped Sparkle releases still appear in the toolbar badge.
    private func checkForAvailableUpdatesAtLaunch() {
        guard isSparkleConfigured() else {
            return
        }

        updateAvailabilityService.checkForAvailableBuilds { [weak self] count in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }

                self.availableUpdateCount = count
                self.updateToolbarUpdateBadges()
            }
        }
    }

    // Supply the last launch-time count to document windows created after the network request completes.
    func currentAvailableUpdateCount() -> Int {
        availableUpdateCount
    }

    // Trigger Sparkle's user-initiated flow so its normal update presentation remains the single install path.
    func checkForUpdatesFromToolbar() {
        guard let updaterController = makeUpdaterControllerIfConfigured() else {
            return
        }

        updaterController.checkForUpdates(nil)
    }

    private func updateToolbarUpdateBadges() {
        for windowController in NSApp.windows.compactMap({ $0.windowController as? TCPViewerWindowController }) {
            windowController.updateAvailableBuildCount(availableUpdateCount)
        }
    }

    private func isSparkleConfigured() -> Bool {
        // Reject unresolved build-setting placeholders so development builds stay quiet.
        let feedURL = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String

        return isResolvedSparkleValue(feedURL) && isResolvedSparkleValue(publicKey)
    }

    private func isResolvedSparkleValue(_ value: String?) -> Bool {
        // Sparkle requires both values before it can safely check for updates.
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }

        return !value.isEmpty && !value.contains("$(")
    }

    private func wireFilterMenu() {
        guard let editMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu else {
            return
        }

        // The packet filters own Cmd-F and Cmd-Option-F, so remove both standard Find conflicts.
        removeFilterShortcutConflicts(in: editMenu)

        if let existingItem = editMenu.items.first(where: { $0.action == #selector(TCPViewerWindowController.focusStructuredFilter(_:)) }) {
            configureFilterMenuItem(existingItem)
            return
        }

        let item = NSMenuItem(
            title: "Filter",
            action: #selector(TCPViewerWindowController.focusStructuredFilter(_:)),
            keyEquivalent: "f"
        )
        configureFilterMenuItem(item)

        let insertionIndex = editMenu.items.firstIndex { $0.title == "Find" } ?? editMenu.items.count
        editMenu.insertItem(item, at: insertionIndex)
    }

    private func wireClearAllPacketsMenu() {
        guard let editMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu else {
            return
        }

        if let existingItem = editMenu.items.first(where: { $0.action == #selector(TCPViewerWindowController.clearAllPackets(_:)) }) {
            configureClearAllPacketsMenuItem(existingItem)
            return
        }

        let item = NSMenuItem(
            title: "Clear All Packets",
            action: #selector(TCPViewerWindowController.clearAllPackets(_:)),
            keyEquivalent: "k"
        )
        configureClearAllPacketsMenuItem(item)

        let insertionIndex = editMenu.items.firstIndex { $0.title == "Find" } ?? editMenu.items.count
        editMenu.insertItem(item, at: insertionIndex)
    }

    private func configureClearAllPacketsMenuItem(_ item: NSMenuItem) {
        item.title = "Clear All Packets"
        item.target = nil
        item.action = #selector(TCPViewerWindowController.clearAllPackets(_:))
        item.keyEquivalent = "k"
        item.keyEquivalentModifierMask = [.command]
    }

    private func configureFilterMenuItem(_ item: NSMenuItem) {
        item.title = "Filter"
        item.target = nil
        item.action = #selector(TCPViewerWindowController.focusStructuredFilter(_:))
        item.keyEquivalent = "f"
        item.keyEquivalentModifierMask = [.command]
    }

    func removeFilterShortcutConflicts(in menu: NSMenu) {
        let findPanelAction = NSSelectorFromString("performFindPanelAction:")

        for item in menu.items {
            let modifiers = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
            let conflictsWithPacketFilter = modifiers == [.command]
                || modifiers == [.command, .option]
            if item.action == findPanelAction,
               item.keyEquivalent.lowercased() == "f",
               conflictsWithPacketFilter {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }

            if let submenu = item.submenu {
                removeFilterShortcutConflicts(in: submenu)
            }
        }
    }

    private func wireHelpMenu() {
        guard let helpMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Help" })?.submenu else {
            return
        }

        addReportBugMenuItem(to: helpMenu)
        let logFolderItem = findOrCreateLogFolderMenuItem(in: helpMenu)
        configureLogFolderMenuItem(logFolderItem)

        let advancedItem = findOrCreateAdvancedMenuItem(in: helpMenu)
        let advancedMenu = advancedItem.submenu ?? NSMenu(title: "Advanced")
        advancedItem.submenu = advancedMenu

        if let existingItem = advancedMenu.items.first(where: { $0.action == #selector(factoryReset(_:)) }) {
            configureFactoryResetMenuItem(existingItem)
            return
        }

        let item = NSMenuItem(title: "Factory Reset…", action: #selector(factoryReset(_:)), keyEquivalent: "")
        configureFactoryResetMenuItem(item)
        advancedMenu.addItem(item)
    }

    // Help › Report a Bug…, above the log folder, as in Device MCP.
    private func addReportBugMenuItem(to helpMenu: NSMenu) {
        guard !helpMenu.items.contains(where: { $0.action == #selector(reportBug(_:)) }) else { return }
        if !helpMenu.items.isEmpty, helpMenu.items.last?.isSeparatorItem == false {
            helpMenu.addItem(NSMenuItem.separator())
        }
        let item = NSMenuItem(title: "Report a Bug…", action: #selector(reportBug(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "ladybug", accessibilityDescription: nil)
        helpMenu.addItem(item)
    }

    private func findOrCreateLogFolderMenuItem(in helpMenu: NSMenu) -> NSMenuItem {
        if let existingItem = helpMenu.items.first(where: { $0.action == #selector(openLogFolder(_:)) || $0.title == "Open Log Folder" }) {
            return existingItem
        }

        let item = NSMenuItem(title: "Open Log Folder", action: #selector(openLogFolder(_:)), keyEquivalent: "")
        if !helpMenu.items.isEmpty, helpMenu.items.last?.isSeparatorItem == false {
            helpMenu.addItem(NSMenuItem.separator())
        }
        helpMenu.addItem(item)
        return item
    }

    private func findOrCreateAdvancedMenuItem(in helpMenu: NSMenu) -> NSMenuItem {
        if let existingItem = helpMenu.items.first(where: { $0.title == "Advanced" }) {
            return existingItem
        }

        let item = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: "Advanced")

        if !helpMenu.items.isEmpty, helpMenu.items.last?.isSeparatorItem == false {
            helpMenu.addItem(NSMenuItem.separator())
        }
        helpMenu.addItem(item)
        return item
    }

    private func configureFactoryResetMenuItem(_ item: NSMenuItem) {
        item.title = "Factory Reset…"
        item.target = self
        item.action = #selector(factoryReset(_:))
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
    }

    private func configureLogFolderMenuItem(_ item: NSMenuItem) {
        item.title = "Open Log Folder"
        item.target = self
        item.action = #selector(openLogFolder(_:))
        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []
    }

    private func presentOpenLogFolderAlert(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.messageText = "Could Not Open Log Folder"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func presentFactoryResetConfirmation() {
        let uninstallHelperCheckbox = NSButton(
            checkboxWithTitle: "Also uninstall the Helper Tool",
            target: nil,
            action: nil
        )
        uninstallHelperCheckbox.state = .off

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Factory Reset TCP Viewer?"
        alert.informativeText = "This will remove TCP Viewer app data, user defaults, saved windows, caches, and local state. This cannot be undone."
        alert.accessoryView = uninstallHelperCheckbox
        alert.addButton(withTitle: "Yes, Reset")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        performFactoryReset(uninstallHelperTool: uninstallHelperCheckbox.state == .on)
    }

    private func performFactoryReset(uninstallHelperTool: Bool) {
        disableAutosavedWindowStateForFactoryReset()
        // A log line written meanwhile would bring back the Logs folder the reset deletes.
        TCPViewerAppLog.shared.setWritesEnabled(false)
        factoryResetService.reset(uninstallHelperTool: uninstallHelperTool) { [weak self] result in
            self?.handleFactoryResetResult(result, uninstallHelperTool: uninstallHelperTool)
        }
    }

    private func handleFactoryResetResult(
        _ result: Result<TCPViewerFactoryResetResult, Error>,
        uninstallHelperTool: Bool
    ) {
        switch result {
        case .success(let resetResult):
            disableAutosavedWindowStateForFactoryReset()
            NSDocumentController.shared.clearRecentDocuments(nil)
            showFactoryResetCompletionAlert(resetResult, uninstallHelperTool: uninstallHelperTool)
            prepareForFactoryResetTermination()
            NSApp.terminate(nil)
        case .failure(let error):
            TCPViewerAppLog.shared.setWritesEnabled(true)
            showFactoryResetFailureAlert(error)
        }
    }

    func prepareForFactoryResetTermination() {
        // Factory Reset already deleted app state, so the next termination must not be cancellable.
        isTerminatingAfterFactoryReset = true
        skipsNextQuitConfirmation = true
    }

    private func showFactoryResetCompletionAlert(
        _ result: TCPViewerFactoryResetResult,
        uninstallHelperTool: Bool
    ) {
        let helperDidNotUninstall = uninstallHelperTool && result.helperToolSnapshot?.status != .notInstalled
        let alert = NSAlert()
        alert.alertStyle = helperDidNotUninstall ? .warning : .informational
        alert.messageText = helperDidNotUninstall ? "Factory Reset Finished With a Helper Tool Warning" : "Factory Reset Complete"
        alert.informativeText = helperDidNotUninstall
            ? "TCP Viewer removed local data, but macOS still reports that the Helper Tool is not fully uninstalled. TCP Viewer will quit now so it can reopen with a clean state."
            : "TCP Viewer removed local data and will quit now. Reopen it to start fresh."
        alert.addButton(withTitle: "Quit")
        alert.runModal()
    }

    private func showFactoryResetFailureAlert(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Factory Reset Failed"
        alert.informativeText = "TCP Viewer could not remove its local data: \(error.localizedDescription)"
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func disableAutosavedWindowStateForFactoryReset() {
        for window in NSApp.windows {
            window.isRestorable = false
            window.disableSnapshotRestoration()
            window.toolbar?.autosavesConfiguration = false
            _ = window.setFrameAutosaveName("")
        }
    }

    private func addLicenseMenuItemIfNeeded(to appMenu: NSMenu) {
        if let existingItem = appMenu.items.first(where: { $0.action == #selector(showLicense(_:)) }) {
            licenseMenuItem = existingItem
            updateLicenseMenuItemTitle()
            return
        }

        let item = NSMenuItem(title: "", action: #selector(showLicense(_:)), keyEquivalent: "")
        item.target = self

        let insertionIndex = appMenu.items.firstIndex { $0.action == #selector(showSettings(_:)) }
            .map { $0 + 1 }
            ?? max(0, appMenu.items.count - 1)
        appMenu.insertItem(NSMenuItem.separator(), at: insertionIndex)
        appMenu.insertItem(item, at: insertionIndex + 1)
        licenseMenuItem = item
        updateLicenseMenuItemTitle()
    }

    private func observeLicenseStatusChanges() {
        licenseStatusObserver = NotificationCenter.default.addObserver(
            forName: TCPViewerLicenseService.statusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateLicenseMenuItemTitle()
            self?.updateMCPServerAvailability()
        }
    }

    // Keep the PRO-only loopback server aligned with license and user preference changes.
    private func observeConfigurationChanges() {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: AppConfiguration.didChangeNotification,
            object: appConfiguration,
            queue: .main
        ) { [weak self] _ in
            self?.updateMCPServerAvailability()
        }
    }

    // MCP runs without PRO too; the command router meters free tool calls.
    private func updateMCPServerAvailability() {
        if appConfiguration.isMCPServerEnabled {
            TCPViewerMCPHTTPServer.shared.start()
        } else {
            TCPViewerMCPHTTPServer.shared.stop()
        }
    }

    private func updateLicenseMenuItemTitle() {
        licenseMenuItem?.title = TCPViewerLicenseService.shared.isLicenseAuthorized
            ? "TCP Viewer License…"
            : "Buy TCP Viewer License…"
    }

    private func verifyLicenseAtLaunch() {
        isVerifyingLicenseAtLaunch = true
        TCPViewerLicenseService.shared.verifyAtLaunch { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isVerifyingLicenseAtLaunch = false
                self.handleLicenseVerificationStatus(status)
            }
        }
    }

    private func verifyLicenseIfNeededForForeground() {
        guard !isVerifyingLicenseAtLaunch else {
            return
        }

        TCPViewerLicenseService.shared.verifyIfNeeded { [weak self] status in
            self?.handleLicenseVerificationStatus(status)
        }
    }

    private func handleLicenseVerificationStatus(_ status: TCPViewerLicenseStatus) {
        guard case .unauthorized(.renewalRequired) = status else {
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.showRenewalRequiredAlertIfNeeded()
        }
    }

    private func showRenewalRequiredAlertIfNeeded() {
        guard (!isCLIBackgroundLaunch || NSApp.isActive), !isShowingRenewalRequiredAlert else {
            return
        }

        isShowingRenewalRequiredAlert = true
        let alert = NSAlert()
        alert.messageText = "TCP Viewer PRO Was Disabled"
        alert.informativeText = TCPViewerLicenseError.renewalRequired.errorDescription ?? "This TCP Viewer build is not covered by your license."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Renew License")
        alert.addButton(withTitle: "OK")

        if alert.runModal() == .alertFirstButtonReturn {
            TCPViewerLicenseWebsiteService.open(.renewLicense)
        }
        isShowingRenewalRequiredAlert = false
    }
}

#if DEBUG
private enum TCPViewerDebugLaunchArgumentFilter {
    private static let reproducerLaunchArgument = "--tcpviewer-run-selection-crash-reproducer"
    private static let reproducerEnvironmentKey = "TCPVIEWER_RUN_SELECTION_CRASH_REPRODUCER"
    private static let ignoredDocumentValues: Set<String> = ["1", "true", "yes"]

    static func filteredDocumentFilenames(_ filenames: [String]) -> [String] {
        guard shouldIgnoreReproducerDocumentArguments else {
            return filenames
        }

        return filenames.filter { filename in
            let value = URL(fileURLWithPath: filename).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return !ignoredDocumentValues.contains(value)
        }
    }

    private static var shouldIgnoreReproducerDocumentArguments: Bool {
        let processInfo = ProcessInfo.processInfo
        return processInfo.arguments.contains(reproducerLaunchArgument) ||
            isTruthy(processInfo.environment[reproducerEnvironmentKey]) ||
            hasTruthyLaunchArgumentValue(in: processInfo.arguments)
    }

    private static func hasTruthyLaunchArgumentValue(in arguments: [String]) -> Bool {
        for (index, argument) in arguments.enumerated() {
            if argument == reproducerEnvironmentKey || argument == "-\(reproducerEnvironmentKey)" {
                let nextIndex = arguments.index(after: index)
                return nextIndex < arguments.endIndex ? isTruthy(arguments[nextIndex]) : true
            }

            if let value = value(afterEqualsSignIn: argument, key: reproducerEnvironmentKey) {
                return isTruthy(value)
            }

            if let value = value(afterEqualsSignIn: argument, key: "-\(reproducerEnvironmentKey)") {
                return isTruthy(value)
            }
        }

        return false
    }

    private static func value(afterEqualsSignIn argument: String, key: String) -> String? {
        guard argument.hasPrefix("\(key)=") else {
            return nil
        }

        return String(argument.dropFirst(key.count + 1))
    }

    private static func isTruthy(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return ignoredDocumentValues.contains(value)
    }
}
#endif

private final class TCPViewerSparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    func feedParameters(for updater: SPUUpdater, sendingSystemProfile sendingProfile: Bool) -> [[String: String]] {
        [
            [
                "key": "platform",
                "value": "macos",
                "displayKey": "Platform",
                "displayValue": "macOS",
            ],
        ]
    }
}
