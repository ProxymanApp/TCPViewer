//
//  BugReportViewController.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit
import Quartz
import UniformTypeIdentifiers

/// The Report a Bug sheet (Help › Report a Bug…, the sidebar's Bug button): a description, the reporter's email,
/// pictures and movies (the window's screenshot first; more from Take Screenshot, a picker or a drop) and the
/// diagnostics if the user allows them. Sent to TCP Viewer's server, which emails it to us, or opened as a GitHub
/// issue instead. The same sheet as Device MCP's Report a Bug, in AppKit.
final class BugReportViewController: NSViewController {
    static let width: CGFloat = 560
    /// The file types the picker offers (the server checks the bytes too).
    static let contentTypes: [UTType] = [.png, .jpeg, .gif, .webP, .heic, UTType("public.avif"), .quickTimeMovie, .mpeg4Movie,
                                         UTType("com.apple.m4v-video")].compactMap { $0 }

    private let viewModel: BugReportViewModel
    /// A fresh picture of the main window (not this sheet), for Take Screenshot.
    private let takeScreenshot: () -> CGImage?

    private let formView = NSStackView()
    private let sentView = NSStackView()
    private let descriptionScrollView = NSTextView.scrollableTextView()
    private var descriptionTextView: NSTextView { descriptionScrollView.documentView as! NSTextView }
    private let descriptionPlaceholder = NSTextField(labelWithString: "What did you do, what happened, and what did you expect?")
    private let emailField = NSTextField()
    private let dropView = BugReportDropView()
    private let attachmentsStack = NSStackView()
    private let screenshotSpinner = NSProgressIndicator()
    private lazy var screenshotButton = BugReportTileButton(symbol: "camera.viewfinder", title: "Take\nScreenshot",
                                                            help: "Attach a screenshot of the TCP Viewer window as it is now")
    private lazy var addButton = BugReportTileButton(symbol: "plus", title: "Add Images\nor Videos…",
                                                     help: "Add images or videos (or drop them here)")
    private let diagnosticsCheckbox = NSButton(checkboxWithTitle: "Attach diagnostics", target: nil, action: nil)
    private let showFilesButton = NSButton(title: "Show Files", target: nil, action: nil)
    private let errorRow = NSStackView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let gitHubButton = NSButton(title: "Open GitHub Issue", target: nil, action: nil)
    private let progressIndicator = NSProgressIndicator()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let sendButton = NSButton(title: "Send", target: nil, action: nil)
    private let sentMessage = NSTextField(wrappingLabelWithString: "")
    private var tiles: [BugReportAttachmentTileView] = []
    /// The attachment Quick Look shows.
    private var previewIndex = 0

    init(viewModel: BugReportViewModel, takeScreenshot: @escaping () -> CGImage?) {
        self.viewModel = viewModel
        self.takeScreenshot = takeScreenshot
        super.init(nibName: nil, bundle: nil)
        viewModel.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The form and Report Sent, one shown at a time, at a fixed width.
    override func loadView() {
        let root = NSStackView(views: [makeForm(), makeSent()])
        root.orientation = .vertical
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        root.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        // Full width, so the separator and the button bar run edge to edge.
        for page in root.arrangedSubviews { page.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        view = root
        render()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        fitWindowToContent()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(descriptionTextView)
    }

    // MARK: Form

    // The fields, then a separator and the button bar.
    private func makeForm() -> NSView {
        let fields = NSStackView(views: [
            makeHeader(),
            field("What happened?", content: makeDescriptionEditor()),
            field("Email", content: makeEmailField()),
            field("Attachments", note: "Only images or videos, max 50 MB", content: makeAttachmentsStrip()),
            makeDiagnosticsRow(),
            makeErrorRow(),
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 18
        fields.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for view in fields.arrangedSubviews where view !== fields.arrangedSubviews.first {
            view.widthAnchor.constraint(equalTo: fields.widthAnchor, constant: -40).isActive = true
        }

        let separator = NSBox()
        separator.boxType = .separator

        formView.setViews([fields, separator, makeButtonBar()], in: .top)
        formView.orientation = .vertical
        formView.spacing = 0
        for view in formView.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: formView.widthAnchor).isActive = true
        }
        return formView
    }

    // The ladybug in its red circle, the title and the subtitle.
    private func makeHeader() -> NSView {
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 20
        badge.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.12).cgColor
        let icon = NSImageView(image: NSImage(systemSymbolName: "ladybug.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 22, weight: .regular))!)
        icon.contentTintColor = .systemRed
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 40),
            badge.heightAnchor.constraint(equalToConstant: 40),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let title = NSTextField(labelWithString: "Report a Bug")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Tell us what went wrong. We read every report.")
        subtitle.textColor = .secondaryLabelColor
        let titles = NSStackView(views: [title, subtitle])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2

        let header = NSStackView(views: [badge, titles])
        header.spacing = 12
        return header
    }

    // A plain-text editor in a rounded box, with a placeholder while it's empty.
    private func makeDescriptionEditor() -> NSView {
        descriptionTextView.font = .systemFont(ofSize: NSFont.systemFontSize)
        descriptionTextView.isRichText = false
        descriptionTextView.allowsUndo = true
        descriptionTextView.drawsBackground = false
        descriptionTextView.textContainerInset = NSSize(width: 0, height: 2)
        descriptionTextView.isAutomaticQuoteSubstitutionEnabled = false
        descriptionTextView.isAutomaticDashSubstitutionEnabled = false
        descriptionTextView.delegate = self
        descriptionTextView.setAccessibilityLabel("What happened?")

        let scrollView = descriptionScrollView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        descriptionPlaceholder.textColor = .placeholderTextColor
        descriptionPlaceholder.translatesAutoresizingMaskIntoConstraints = false

        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 8
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = .textBackgroundColor
        box.contentViewMargins = .zero
        let content = NSView()
        content.addSubview(scrollView)
        content.addSubview(descriptionPlaceholder)
        box.contentView = content
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: 130),
            scrollView.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            // Where the text view's first line starts.
            descriptionPlaceholder.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            descriptionPlaceholder.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 11),
        ])
        return box
    }

    // The reply address, with a gray placeholder.
    private func makeEmailField() -> NSView {
        emailField.bezelStyle = .roundedBezel
        emailField.placeholderString = "you@example.com"
        emailField.stringValue = viewModel.email
        emailField.delegate = self
        emailField.setAccessibilityLabel("Email")
        return emailField
    }

    // A horizontal strip of tiles that takes dropped files: the screenshot spinner, the attachments, then Take Screenshot and Add.
    private func makeAttachmentsStrip() -> NSView {
        attachmentsStack.orientation = .horizontal
        // Top-aligned: the tiles' names hang below their boxes, which line up with the Take Screenshot and Add boxes.
        attachmentsStack.alignment = .top
        attachmentsStack.spacing = 10
        attachmentsStack.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        attachmentsStack.translatesAutoresizingMaskIntoConstraints = false

        screenshotSpinner.style = .spinning
        screenshotSpinner.controlSize = .small
        screenshotSpinner.toolTip = "Saving the window's screenshot…"
        screenshotSpinner.translatesAutoresizingMaskIntoConstraints = false
        let spinnerBox = NSBox()
        spinnerBox.boxType = .custom
        spinnerBox.titlePosition = .noTitle
        spinnerBox.cornerRadius = BugReportTileMetrics.cornerRadius
        spinnerBox.borderWidth = 0
        spinnerBox.fillColor = .quaternaryLabelColor
        spinnerBox.contentViewMargins = .zero
        spinnerBox.contentView?.addSubview(screenshotSpinner)
        spinnerBox.identifier = NSUserInterfaceItemIdentifier("spinner")
        spinnerBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spinnerBox.widthAnchor.constraint(equalToConstant: BugReportTileMetrics.size.width),
            spinnerBox.heightAnchor.constraint(equalToConstant: BugReportTileMetrics.size.height),
            screenshotSpinner.centerXAnchor.constraint(equalTo: spinnerBox.centerXAnchor),
            screenshotSpinner.centerYAnchor.constraint(equalTo: spinnerBox.centerYAnchor),
        ])
        attachmentsStack.addArrangedSubview(spinnerBox)

        screenshotButton.onClick = { [weak self] in self?.takeScreenshotClicked() }
        addButton.onClick = { [weak self] in self?.pickFiles() }
        attachmentsStack.addArrangedSubview(screenshotButton)
        attachmentsStack.addArrangedSubview(addButton)

        let clipView = NSClipView()
        clipView.drawsBackground = false
        let scrollView = NSScrollView()
        scrollView.contentView = clipView
        scrollView.documentView = attachmentsStack
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.verticalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        dropView.onDrop = { [weak self] urls in self?.viewModel.add(urls) }
        dropView.addSubview(scrollView)
        dropView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: dropView.topAnchor, constant: 6),
            scrollView.bottomAnchor.constraint(equalTo: dropView.bottomAnchor, constant: -6),
            scrollView.leadingAnchor.constraint(equalTo: dropView.leadingAnchor, constant: 6),
            scrollView.trailingAnchor.constraint(equalTo: dropView.trailingAnchor, constant: -6),
            scrollView.heightAnchor.constraint(equalToConstant: BugReportTileMetrics.height + 4),
            attachmentsStack.topAnchor.constraint(equalTo: clipView.topAnchor),
            attachmentsStack.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            attachmentsStack.heightAnchor.constraint(equalTo: clipView.heightAnchor),
        ])
        return dropView
    }

    // Attach diagnostics, Show Files, and what the files hold.
    private func makeDiagnosticsRow() -> NSView {
        diagnosticsCheckbox.target = self
        diagnosticsCheckbox.action = #selector(diagnosticsToggled(_:))
        showFilesButton.controlSize = .small
        showFilesButton.bezelStyle = .push
        showFilesButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        showFilesButton.toolTip = "See the diagnostics files that would be sent, in Finder"
        showFilesButton.target = self
        showFilesButton.action = #selector(showFilesClicked)
        let row = NSStackView(views: [diagnosticsCheckbox, showFilesButton])
        row.spacing = 8

        let caption = NSTextField(labelWithString: "App, capture and device info and recent logs, without addresses, host names or personal names.")
        caption.font = .systemFont(ofSize: 10)
        caption.textColor = .secondaryLabelColor
        let indented = NSStackView(views: [caption])
        indented.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

        let stack = NSStackView(views: [row, indented])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }

    // The last problem, in red, hidden when there is none.
    private func makeErrorRow() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Error")!)
        icon.contentTintColor = .systemRed
        icon.setContentHuggingPriority(.required, for: .horizontal)
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 12)
        errorRow.setViews([icon, errorLabel], in: .leading)
        errorRow.alignment = .firstBaseline
        errorRow.spacing = 6
        return errorRow
    }

    // Open GitHub Issue on the left; progress, Cancel and Send on the right.
    private func makeButtonBar() -> NSView {
        gitHubButton.image = NSImage(systemSymbolName: "arrow.up.forward.square", accessibilityDescription: nil)
        gitHubButton.imagePosition = .imageLeading
        gitHubButton.bezelStyle = .push
        gitHubButton.toolTip = "Open a GitHub issue with your description instead. Add the attachments there: Finder shows them."
        gitHubButton.target = self
        gitHubButton.action = #selector(openGitHubIssueClicked)

        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = false
        progressIndicator.minValue = 0
        progressIndicator.maxValue = 1
        progressIndicator.controlSize = .small
        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.widthAnchor.constraint(equalToConstant: 90).isActive = true

        cancelButton.bezelStyle = .push
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        sendButton.bezelStyle = .push
        sendButton.keyEquivalent = "\r"
        sendButton.target = self
        sendButton.action = #selector(sendClicked)

        let bar = NSStackView(views: [gitHubButton, NSView(), progressIndicator, cancelButton, sendButton])
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 14, left: 20, bottom: 14, right: 20)
        bar.arrangedSubviews[1].setContentHuggingPriority(.init(1), for: .horizontal)
        return bar
    }

    /// A titled field; `note`, a hint in small gray type, sits right of the title on its line.
    private func field(_ title: String, note: String? = nil, content: NSView) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        var titleViews: [NSView] = [titleLabel]
        if let note {
            let noteLabel = NSTextField(labelWithString: note)
            noteLabel.font = .systemFont(ofSize: 10)
            noteLabel.textColor = .secondaryLabelColor
            titleViews.append(noteLabel)
        }
        let titleRow = NSStackView(views: titleViews)
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 8

        let stack = NSStackView(views: [titleRow, content])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        content.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    // MARK: Sent

    // Report Sent: a checkmark, the thanks and Done.
    private func makeSent() -> NSView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 44, weight: .regular))!)
        icon.contentTintColor = .systemGreen
        let title = NSTextField(labelWithString: "Report Sent")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        sentMessage.textColor = .secondaryLabelColor
        sentMessage.alignment = .center
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.bezelStyle = .push
        done.keyEquivalent = "\r"

        sentView.setViews([icon, title, sentMessage, done], in: .top)
        sentView.orientation = .vertical
        sentView.alignment = .centerX
        sentView.spacing = 10
        sentView.setCustomSpacing(14, after: icon)
        sentView.setCustomSpacing(20, after: sentMessage)
        sentView.edgeInsets = NSEdgeInsets(top: 32, left: 32, bottom: 32, right: 32)
        sentMessage.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 64).isActive = true
        return sentView
    }

    // MARK: Rendering

    // Shows the view model's state: the page, the fields' enabled state, the tiles, the error, progress and Send.
    private func render() {
        let sending = viewModel.isSending
        if viewModel.phase == .sent {
            sentMessage.stringValue = "Thanks! We'll reply to \(viewModel.submission.trimmedEmail) if we need more details."
        }
        formView.isHidden = viewModel.phase == .sent
        sentView.isHidden = viewModel.phase != .sent

        descriptionPlaceholder.isHidden = !viewModel.description.isEmpty
        descriptionTextView.isEditable = !sending
        emailField.isEnabled = !sending
        if emailField.stringValue != viewModel.email, emailField.currentEditor() == nil {
            emailField.stringValue = viewModel.email
        }
        renderAttachments(enabled: !sending)

        diagnosticsCheckbox.state = viewModel.includesDiagnostics ? .on : .off
        diagnosticsCheckbox.isEnabled = !sending
        showFilesButton.isEnabled = !sending

        errorLabel.stringValue = viewModel.error ?? ""
        errorRow.isHidden = viewModel.error == nil

        gitHubButton.isEnabled = !sending
        if case .sending(let fraction) = viewModel.phase {
            progressIndicator.isHidden = false
            progressIndicator.doubleValue = fraction
            progressIndicator.toolTip = "Sending… \(Int(fraction * 100))%"
        } else {
            progressIndicator.isHidden = true
        }
        sendButton.title = sending ? "Sending…" : "Send"
        sendButton.isEnabled = viewModel.sendProblem == nil && !sending
        sendButton.toolTip = viewModel.sendProblem ?? "Send the report to the TCP Viewer team"

        fitWindowToContent()
    }

    // The sheet grows and shrinks with its content: an error line, Report Sent.
    private func fitWindowToContent() {
        guard let window = view.window else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        if window.contentRect(forFrameRect: window.frame).size != size { window.setContentSize(size) }
    }

    // Reuse the tiles still attached so their thumbnails don't reload; keep the boxes last.
    private func renderAttachments(enabled: Bool) {
        let ids = viewModel.attachments.map(\.id)
        for tile in tiles where !ids.contains(tile.attachment.id) {
            attachmentsStack.removeArrangedSubview(tile)
            tile.removeFromSuperview()
        }
        tiles = viewModel.attachments.map { attachment in
            if let tile = tiles.first(where: { $0.attachment.id == attachment.id }) { return tile }
            let tile = BugReportAttachmentTileView(attachment: attachment)
            tile.onOpen = { [weak self] in self?.preview(attachment.id) }
            tile.onRemove = { [weak self] in self?.viewModel.remove(id: attachment.id) }
            return tile
        }
        let spinner = attachmentsStack.arrangedSubviews.first { $0.identifier?.rawValue == "spinner" }
        spinner?.isHidden = viewModel.pendingScreenshots == 0
        if viewModel.pendingScreenshots > 0 { screenshotSpinner.startAnimation(nil) } else { screenshotSpinner.stopAnimation(nil) }
        // Spinner, tiles in order, then Take Screenshot and Add.
        for (index, tile) in tiles.enumerated() {
            let position = index + 1
            let current = attachmentsStack.arrangedSubviews.firstIndex(of: tile)
            if current != position {
                // A new tile isn't arranged yet; NSStackView asserts on removing one that isn't.
                if current != nil { attachmentsStack.removeArrangedSubview(tile) }
                attachmentsStack.insertArrangedSubview(tile, at: position)
            }
            tile.isEnabled = enabled
        }
        screenshotButton.isHidden = !viewModel.canAddAttachments
        addButton.isHidden = !viewModel.canAddAttachments
        screenshotButton.isEnabled = enabled
        addButton.isEnabled = enabled
        dropView.acceptsDrops = enabled
    }

    // MARK: Actions

    // Attaches a new picture of the main window.
    private func takeScreenshotClicked() {
        guard let image = takeScreenshot() else {
            NSSound.beep()
            return
        }
        viewModel.addScreenshot(image)
    }

    // An open panel for images and videos, over the sheet.
    private func pickFiles() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.contentTypes
        panel.prompt = "Add"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            self?.viewModel.add(panel.urls)
        }
    }

    @objc private func diagnosticsToggled(_ sender: NSButton) {
        viewModel.includesDiagnostics = sender.state == .on
    }

    @objc private func showFilesClicked() {
        viewModel.showDiagnostics()
    }

    @objc private func openGitHubIssueClicked() {
        viewModel.openGitHubIssue()
        close(keepFiles: true)
    }

    @objc private func cancelClicked() {
        close(keepFiles: false)
    }

    @objc private func sendClicked() {
        viewModel.send()
    }

    @objc private func doneClicked() {
        close(keepFiles: false)
    }

    // Ends the sheet; `keepFiles` keeps the attachments a while for a GitHub issue.
    private func close(keepFiles: Bool) {
        viewModel.close(keepFiles: keepFiles)
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
        guard let window = view.window else { return }
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
    }

    // MARK: Quick Look

    // Images at full size and videos playing, the arrows going through every attachment.
    private func preview(_ id: BugReportSubmission.Attachment.ID) {
        guard let index = viewModel.attachments.firstIndex(where: { $0.id == id }) else { return }
        previewIndex = index
        // Quick Look finds its controller through the key window's responder chain, which passes this controller
        // only from inside its view.
        if let window = view.window, (window.firstResponder as? NSView)?.isDescendant(of: view) != true {
            window.makeFirstResponder(descriptionTextView)
        }
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible, panel.dataSource === self {
            panel.reloadData()
            panel.currentPreviewItemIndex = index
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = previewIndex
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }
}

extension BugReportViewController: QLPreviewPanelDataSource {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        viewModel.attachments.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        viewModel.attachments.indices.contains(index) ? viewModel.attachments[index].url as NSURL : nil
    }
}

extension BugReportViewController: BugReportViewModelDelegate {
    func bugReportViewModelDidChange(_ viewModel: BugReportViewModel) {
        guard isViewLoaded else { return }
        render()
    }
}

extension BugReportViewController: NSTextViewDelegate, NSTextFieldDelegate {
    func textDidChange(_ notification: Notification) {
        viewModel.description = descriptionTextView.string
    }

    func controlTextDidChange(_ notification: Notification) {
        viewModel.email = emailField.stringValue
    }
}
