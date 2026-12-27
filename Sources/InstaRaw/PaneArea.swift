import AppKit

/// One photo, or up to four side by side.
final class PaneArea: NSView {
    static let most = 4
    let panes = (0..<PaneArea.most).map { _ in PhotoView() }
    var count = 1 { didSet { if count != oldValue { needsLayout = true; layoutSubtreeIfNeeded() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        panes.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let rows = count == 4 ? 2 : 1, columns = count == 4 ? 2 : count, gap: CGFloat = 4
        let width = (bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns), height = (bounds.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        for (number, pane) in panes.enumerated() {
            pane.isHidden = number >= count
            guard number < count else { continue }
            let column = CGFloat(number % columns), row = CGFloat(rows - 1 - number / columns)
            pane.frame = NSRect(x: column * (width + gap), y: row * (height + gap), width: width, height: height)
        }
    }
}
