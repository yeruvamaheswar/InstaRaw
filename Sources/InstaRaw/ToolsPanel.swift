import AppKit

/// The right side: every action as a button with its key on it, and facts about the photo and the shoot.
final class ToolsPanel: NSScrollView {
    struct State: Equatable {
        var enabled: Set<Command> = [], on: Set<Command> = []
        var stars = 0, canRate = false
        var kept = 0, rejected = 0, starred = 0, total = 0
        var details: [String] = []
    }

    static let width: CGFloat = 230
    var onCommand: (Command) -> Void = { _ in }
    var onRate: (Int) -> Void = { _ in }
    let decide = NSStackView(), look = NSStackView()
    private(set) var keysButton: NSView!
    private var buttons: [Command: KeyButton] = [:]
    private var stars: [NSButton] = []
    private let starNote = ToolsPanel.text(), shoot = ToolsPanel.text(), details = ToolsPanel.text()
    private let detailsTitle = ToolsPanel.heading("Photo")

    var state = State() { didSet { if state != oldValue { update() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false

        let marks = NSStackView(views: [button(.keep), button(.reject)])
        marks.distribution = .fillEqually
        marks.spacing = 6
        for count in 1...5 {
            let star = NSButton(title: "★", target: self, action: #selector(rate))
            star.tag = count
            star.isBordered = false
            star.refusesFirstResponder = true
            star.setAccessibilityLabel(count == 1 ? "1 star" : "\(count) stars")
            stars.append(star)
        }
        let row = NSStackView(views: stars + [NSView(), starNote])
        row.spacing = 2
        fill(decide, "Decide", [marks, row, button(.clear), button(.trash), button(.undo)])
        fill(look, "Look Closer", [.zoom, .compare, .focus, .exposure, .bursts].map(button))
        let whole = NSStackView(), photo = NSStackView(), help = NSStackView()
        fill(whole, "This Shoot", [shoot, button(.copyKeepers), button(.trashRejects)])
        photo.addArrangedSubview(detailsTitle)
        fill(photo, nil, [details])
        keysButton = button(.keys)
        fill(help, nil, [keysButton])

        let all = NSStackView(views: [decide, look, whole, photo, help])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 18
        all.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        all.translatesAutoresizingMaskIntoConstraints = false
        let page = Flipped()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(all)
        documentView = page
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), page.topAnchor.constraint(equalTo: contentView.topAnchor),
            page.widthAnchor.constraint(equalToConstant: Self.width),
            all.leadingAnchor.constraint(equalTo: page.leadingAnchor), all.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            all.topAnchor.constraint(equalTo: page.topAnchor), all.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ] + [decide, look, whole, photo, help].map { $0.widthAnchor.constraint(equalToConstant: Self.width - 24) })
        update()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ command: Command) -> KeyButton {
        let button = KeyButton(title: command.title, key: command.key) { [weak self] in self?.onCommand(command) }
        buttons[command] = button
        return button
    }

    private func fill(_ stack: NSStackView, _ title: String?, _ views: [NSView]) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        if let title { stack.addArrangedSubview(Self.heading(title)) }
        for view in views {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private static func heading(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func text() -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = false
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Clicking the star a photo already has clears its stars.
    @objc private func rate(_ star: NSButton) { onRate(star.tag == state.stars ? 0 : star.tag) }

    private func update() {
        for (command, button) in buttons {
            button.isEnabled = state.enabled.contains(command)
            button.isOn = state.on.contains(command)
        }
        for star in stars {
            star.isEnabled = state.canRate
            let color: NSColor = star.tag <= state.stars ? .systemYellow : NSColor(white: 1, alpha: state.canRate ? 0.3 : 0.12)
            star.attributedTitle = NSAttributedString(string: "★", attributes: [.font: NSFont.systemFont(ofSize: 19), .foregroundColor: color])
        }
        starNote.stringValue = state.canRate || state.total == 0 ? "1 – 5" : "RAW only"
        shoot.stringValue = state.total == 0 ? "No photos open" : "\(state.kept) kept, \(state.rejected) rejected, \(state.starred) with stars, of \(state.total)"
        detailsTitle.isHidden = state.details.isEmpty
        details.stringValue = state.details.joined(separator: "\n")
    }
}

private final class Flipped: NSView { override var isFlipped: Bool { true } }

/// A button with its key at the right. It leaves the keyboard with the photo.
final class KeyButton: NSButton {
    private let key: String, run: () -> Void
    private var hovered = false { didSet { needsDisplay = true } }
    var isOn = false { didSet { if isOn != oldValue { needsDisplay = true; setAccessibilityValue(isOn ? "on" : "off") } } }

    init(title: String, key: String, run: @escaping () -> Void) {
        self.key = key
        self.run = run
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        refusesFirstResponder = true
        target = self
        action = #selector(clicked)
        setAccessibilityLabel(key.isEmpty ? title : "\(title), key \(key)")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func clicked() { run() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 28) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let fill = isOn ? NSColor.controlAccentColor : NSColor(white: 1, alpha: isHighlighted ? 0.24 : hovered && isEnabled ? 0.16 : 0.08)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let ink = NSColor(white: 1, alpha: isEnabled ? 0.92 : 0.3)
        let cap = NSAttributedString(string: key, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: ink])
        let capWidth = key.isEmpty ? 0 : max(20, cap.size().width + 10)
        if capWidth > 0 {
            let box = NSRect(x: bounds.maxX - capWidth - 5, y: bounds.midY - 9, width: capWidth, height: 18)
            NSColor(white: isOn ? 1 : 0, alpha: isOn ? 0.2 : 0.35).setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
            cap.draw(at: NSPoint(x: box.midX - cap.size().width / 2, y: box.midY - cap.size().height / 2))
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: ink, .paragraphStyle: style])
        let height = text.size().height
        text.draw(in: NSRect(x: 9, y: bounds.midY - height / 2, width: bounds.width - capWidth - 18, height: height))
    }
}
