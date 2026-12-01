//
//  BugReportSidebarButton.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 1/12/26.
//

import AppKit

/// The Bug button at the bottom of the sidebar, beside the filter field: a capsule as tall as the field, a ladybug
/// and "Bug", darker while pressed. It sends `reportBug(_:)` up the responder chain to the app delegate.
///
/// A plain control rather than an NSButton: a borderless NSButton in the sidebar draws its own dark bezel on recent
/// macOS, which no fill over it can lighten to the filter field's gray.
final class BugReportSidebarButton: NSControl {
    private let content: NSStackView
    private var isPressed = false {
        didSet { needsDisplay = true }
    }

    init() {
        let icon = NSImageView(image: NSImage(systemSymbolName: "ladybug", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "Bug")
        title.font = .systemFont(ofSize: 12)
        content = NSStackView(views: [icon, title])
        content.spacing = 5
        content.translatesAutoresizingMaskIntoConstraints = false
        super.init(frame: .zero)
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        target = nil
        action = #selector(TCPViewerBugReportResponder.reportBug(_:))
        toolTip = "Report a bug"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Report a Bug")
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: content.fittingSize.width + 20, height: 28)
    }

    // The filter field's translucent gray, a step stronger while pressed. Picked by hand: in the sidebar's vibrant
    // appearance the label colors resolve to dark tints meant for vibrancy blending, which drew a near-black capsule.
    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            .map { [.darkAqua, .vibrantDark].contains($0) } ?? false
        let alpha: CGFloat = isPressed ? 0.2 : (isDark ? 0.1 : 0.06)
        (isDark ? NSColor.white : NSColor.black).withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        sendAction(action, to: target)
    }

    override func accessibilityPerformPress() -> Bool {
        sendAction(action, to: target)
    }
}
