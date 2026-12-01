//
//  BugReportAttachmentViews.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit
import QuickLookThumbnailing

/// The size of an attachment's picture, and of the Take Screenshot and Add boxes beside them.
enum BugReportTileMetrics {
    static let size = NSSize(width: 104, height: 72)
    static let cornerRadius: CGFloat = 8
    /// The picture, its name below it and the gap between.
    static let height: CGFloat = size.height + 4 + 13
}

/// An image or video: its thumbnail (a click previews it), a play badge for videos, its name, and a button to remove it.
final class BugReportAttachmentTileView: NSView {
    let attachment: BugReportSubmission.Attachment
    var onOpen: (() -> Void)?
    var onRemove: (() -> Void)?
    var isEnabled = true {
        didSet { removeButton.isEnabled = isEnabled }
    }

    private let thumbnail = BugReportThumbnailView()
    private let removeButton = NSButton()
    private let nameLabel = NSTextField(labelWithString: "")

    init(attachment: BugReportSubmission.Attachment) {
        self.attachment = attachment
        super.init(frame: NSRect(origin: .zero, size: NSSize(width: BugReportTileMetrics.size.width, height: BugReportTileMetrics.height)))
        setUp()
        loadThumbnail()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The thumbnail, the remove button over its corner and the name below it.
    private func setUp() {
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.bytes), countStyle: .file)
        thumbnail.placeholderSymbol = attachment.media.isVideo ? "film" : "photo"
        thumbnail.showsPlayBadge = attachment.media.isVideo
        thumbnail.toolTip = "\(attachment.name), \(size). Click to preview it."
        thumbnail.onClick = { [weak self] in self?.onOpen?() }
        thumbnail.setAccessibilityLabel("\(attachment.name), \(size)")
        thumbnail.translatesAutoresizingMaskIntoConstraints = false

        removeButton.isBordered = false
        removeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove \(attachment.name)")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, NSColor.black.withAlphaComponent(0.6)])))
        removeButton.imagePosition = .imageOnly
        removeButton.toolTip = "Remove \(attachment.name)"
        removeButton.setAccessibilityLabel("Remove \(attachment.name)")
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.stringValue = attachment.name
        nameLabel.font = .systemFont(ofSize: 10)
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setAccessibilityElement(false)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(thumbnail)
        addSubview(removeButton)
        addSubview(nameLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: BugReportTileMetrics.size.width),
            heightAnchor.constraint(equalToConstant: BugReportTileMetrics.height),
            thumbnail.topAnchor.constraint(equalTo: topAnchor),
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: BugReportTileMetrics.size.width),
            thumbnail.heightAnchor.constraint(equalToConstant: BugReportTileMetrics.size.height),
            removeButton.topAnchor.constraint(equalTo: thumbnail.topAnchor, constant: 4),
            removeButton.trailingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: -4),
            nameLabel.topAnchor.constraint(equalTo: thumbnail.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    // Quick Look draws the picture, or a movie's first frame, off the main thread.
    private func loadThumbnail() {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: attachment.url, size: BugReportTileMetrics.size, scale: scale,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.cgImage else { return }
            DispatchQueue.main.async { self?.thumbnail.image = image }
        }
    }

    @objc private func removeClicked() {
        onRemove?()
    }
}

/// A rounded picture filling its box (cropped, not letterboxed), with a hairline border and an optional play badge.
final class BugReportThumbnailView: NSView {
    var image: CGImage? {
        didSet { needsDisplay = true; placeholder.isHidden = image != nil }
    }
    var placeholderSymbol = "photo" {
        didSet { placeholder.image = NSImage(systemSymbolName: placeholderSymbol, accessibilityDescription: nil) }
    }
    var showsPlayBadge = false {
        didSet { playBadge.isHidden = !showsPlayBadge }
    }
    var onClick: (() -> Void)?

    private let placeholder = NSImageView()
    private let playBadge = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = BugReportTileMetrics.cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.contentsGravity = .resizeAspectFill

        placeholder.image = NSImage(systemSymbolName: placeholderSymbol, accessibilityDescription: nil)
        placeholder.contentTintColor = .secondaryLabelColor
        playBadge.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, NSColor.black.withAlphaComponent(0.45)])))
        playBadge.isHidden = true
        for view in [placeholder, playBadge] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: centerXAnchor),
                view.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    // Dynamic colors resolve here, so the border and fill follow light and dark mode.
    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.contents = image
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// A dashed box the size of a tile, with a symbol and a caption: Take Screenshot, Add Images or Videos….
final class BugReportTileButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet { alphaValue = isEnabled ? 1 : 0.5 }
    }

    private let imageView = NSImageView()
    private let label: NSTextField
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    init(symbol: String, title: String, help: String) {
        label = NSTextField(wrappingLabelWithString: title)
        super.init(frame: NSRect(origin: .zero, size: BugReportTileMetrics.size))
        imageView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 17, weight: .regular))
        imageView.contentTintColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.isSelectable = false
        let stack = NSStackView(views: [imageView, label])
        stack.orientation = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: BugReportTileMetrics.size.width),
            heightAnchor.constraint(equalToConstant: BugReportTileMetrics.size.height),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -8),
        ])
        toolTip = help
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title.replacingOccurrences(of: "\n", with: " "))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: BugReportTileMetrics.cornerRadius,
                                yRadius: BugReportTileMetrics.cornerRadius)
        if isPressed {
            NSColor.quaternaryLabelColor.setFill()
            path.fill()
        }
        path.lineWidth = 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.tertiaryLabelColor.setStroke()
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }
}

/// The attachments strip's background: takes dropped files and lights up while they hover over it.
final class BugReportDropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var acceptsDrops = true
    private var isTargeted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isTargeted else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrops, !fileURLs(sender).isEmpty else { return [] }
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        let urls = fileURLs(sender)
        guard acceptsDrops, !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }

    private func fileURLs(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
