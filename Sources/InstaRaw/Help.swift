import AppKit

/// Every shortcut on one sheet, over the whole window.
final class KeySheet: NSView {
    var onClose: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.94).cgColor
        let columns = NSStackView(views: Command.sheet.map { groups in
            // The empty view takes the free space below a short column.
            let column = NSStackView(views: groups.map(Self.group) + [NSView()])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 22
            return column
        })
        columns.alignment = .top
        columns.spacing = 28
        let title = Self.label("All Shortcuts", size: 20, weight: .semibold), note = Self.label("Press ? or Esc to close", size: 12, color: .secondaryLabelColor)
        let page = NSStackView(views: [title, columns, note])
        page.orientation = .vertical
        page.spacing = 22
        page.translatesAutoresizingMaskIntoConstraints = false
        addSubview(page)
        NSLayoutConstraint.activate([page.centerXAnchor.constraint(equalTo: centerXAnchor), page.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Nothing under the sheet can be clicked by accident.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { onClose() }
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
    override func smartMagnify(with event: NSEvent) {}

    private static func group(_ group: (title: String, rows: [(key: String, title: String)])) -> NSView {
        let grid = NSGridView(views: group.rows.map { [label($0.key, size: 12, weight: .semibold), label($0.title, size: 12.5)] })
        grid.column(at: 0).width = 62
        grid.rowSpacing = 7
        grid.columnSpacing = 8
        let stack = NSStackView(views: [label(group.title, size: 11, weight: .semibold, color: .secondaryLabelColor), grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setHuggingPriority(.required, for: .vertical)
        return stack
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }
}

/// A few tips that point at the main parts of the window.
final class Tour: NSObject {
    struct Tip { let view: NSView, edge: NSRectEdge, title: String, text: String }
    private let tips: [Tip]
    private var place = 0
    private let popover = NSPopover()
    private let onEnd: () -> Void

    init(_ tips: [Tip], onEnd: @escaping () -> Void) {
        self.tips = tips
        self.onEnd = onEnd
        super.init()
        popover.behavior = .applicationDefined
        popover.animates = false
        show()
    }

    @objc func next() {
        place += 1
        if place < tips.count { show() } else { end() }
    }

    @objc func end() {
        popover.close()
        onEnd()
    }

    private func show() {
        let tip = tips[place], isLast = place == tips.count - 1
        let title = NSTextField(labelWithString: tip.title), text = NSTextField(wrappingLabelWithString: tip.text), count = NSTextField(labelWithString: "\(place + 1) of \(tips.count)")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        text.isSelectable = false
        text.preferredMaxLayoutWidth = 250
        count.textColor = .secondaryLabelColor
        let next = NSButton(title: isLast ? "Done" : "Next", target: self, action: #selector(next)), skip = NSButton(title: "Skip", target: self, action: #selector(end))
        next.bezelColor = .controlAccentColor
        skip.isHidden = isLast
        for button in [next, skip] { button.refusesFirstResponder = true }
        let row = NSStackView(views: [count, NSView(), skip, next]), page = NSStackView(views: [title, text, row])
        page.orientation = .vertical
        page.alignment = .leading
        page.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        row.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let controller = NSViewController()
        controller.view = page
        popover.close()
        popover.contentViewController = controller
        popover.contentSize = page.fittingSize
        tip.view.scrollToVisible(tip.view.bounds)
        popover.show(relativeTo: tip.view.visibleRect, of: tip.view, preferredEdge: tip.edge)
        // The keys keep working on the photo.
        tip.view.window?.makeKey()
    }
}
