import AppKit
import InstaRawCore

/// Draws one photo: fitted to the window, or zoomed with panning.
final class PhotoView: NSView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onZoom: () -> Void = {}
    var onPan: () -> Void = {}
    /// Called on a mouse press. True when the press only picked this photo, so it does not zoom.
    var onPress: () -> Bool = { false }
    var onDrop: ([URL]) -> Void = { _ in }
    var viewport = Viewport() { didSet { if viewport != oldValue { place() } } }
    /// True when the photo is drawn larger than it fits.
    var zoomed: Bool { viewport.scale != nil && shownScale > (picture.map { Viewport.fit(actual($0), in: bounds.size) } ?? 1) }
    private(set) var picture: DecodedPhoto?
    /// The photo on screen. It trails the current photo until the first picture is decoded.
    private(set) var url: URL?
    private var dragged = false, picked = false
    private let photoLayer = CALayer()
    private let checkLayer = CALayer()
    /// The photo and check that the layer over the photo belongs to.
    private(set) var checked: String?
    private let caption = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(photoLayer)
        photoLayer.addSublayer(checkLayer)
        layer?.borderColor = NSColor.white.cgColor
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = .white
        caption.lineBreakMode = .byTruncatingMiddle
        caption.wantsLayer = true
        caption.layer?.zPosition = 1
        caption.shadow = { let s = NSShadow(); s.shadowColor = .black; s.shadowBlurRadius = 4; return s }()
        addSubview(caption)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
    override func layout() { super.layout(); caption.frame = NSRect(x: 10, y: 8, width: max(0, bounds.width - 20), height: 18); place() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    /// Text and a border for side by side. nil when the photo is alone.
    func label(_ text: String?, isCurrent: Bool) {
        caption.stringValue = text ?? ""
        layer?.borderWidth = text != nil && isCurrent ? 2 : 0
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); place() }

    func show(_ picture: DecodedPhoto?, of url: URL? = nil, committed: @escaping () -> Void = {}) {
        self.picture = picture
        if url != self.url { show(check: nil, for: nil) }
        self.url = url
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(committed)
        photoLayer.contents = picture?.contents
        place()
        CATransaction.commit()
    }

    /// Draws `contents` over the photo. nil removes it.
    func show(check contents: Any?, for checked: String?) {
        self.checked = checked
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        checkLayer.contents = contents
        CATransaction.commit()
    }

    /// The photo's size in points at 100%.
    private func actual(_ picture: DecodedPhoto) -> CGSize {
        let pixel = window?.backingScaleFactor ?? 2
        return CGSize(width: picture.fullSize.width / pixel, height: picture.fullSize.height / pixel)
    }

    /// The scale on screen. 1 is 100%.
    var shownScale: CGFloat { picture.map { viewport.shown(actual($0), in: bounds.size) } ?? 1 }

    /// Between the whole photo and 100%.
    func toggleZoom(at point: CGPoint? = nil) {
        guard picture != nil else { return }
        var next = viewport
        if !zoomed, let point, photoLayer.frame.contains(point) {
            next.center = CGPoint(x: (point.x - photoLayer.frame.minX) / photoLayer.frame.width, y: (point.y - photoLayer.frame.minY) / photoLayer.frame.height)
        }
        next.scale = zoomed || viewport.scale ?? 0 >= 1 ? nil : 1
        viewport = next
        onZoom()
    }

    private func place() {
        guard let picture, bounds.width > 0, bounds.height > 0 else { return }
        let pixel = window?.backingScaleFactor ?? 2, size = actual(picture)
        // Between photos of different shapes the stored point stays, and only this photo's drawing is held at its edge.
        var inside = viewport
        inside.clamp(size, in: bounds.size)
        var frame = inside.frame(size, in: bounds.size)
        if zoomed { frame.origin = CGPoint(x: (frame.minX * pixel).rounded() / pixel, y: (frame.minY * pixel).rounded() / pixel) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        photoLayer.frame = frame
        checkLayer.frame = photoLayer.bounds
        CATransaction.commit()
    }

    private func pan(x: CGFloat, y: CGFloat) {
        guard zoomed, let picture else { return }
        var next = viewport
        next.clamp(actual(picture), in: bounds.size)
        next.center.x -= x / photoLayer.frame.width
        next.center.y -= y / photoLayer.frame.height
        next.clamp(actual(picture), in: bounds.size)
        viewport = next
        onPan()
    }

    /// A pinch on the trackpad.
    override func magnify(with event: NSEvent) {
        guard let picture, bounds.width > 0, bounds.height > 0 else { return }
        var next = viewport
        next.zoom(by: max(0.1, 1 + event.magnification), at: convert(event.locationInWindow, from: nil), photo: actual(picture), view: bounds.size)
        guard next != viewport else { return }
        viewport = next
        onZoom()
    }

    /// A double tap with two fingers.
    override func smartMagnify(with event: NSEvent) { toggleZoom(at: convert(event.locationInWindow, from: nil)) }

    override func scrollWheel(with event: NSEvent) { pan(x: event.scrollingDeltaX, y: -event.scrollingDeltaY) }
    override func mouseDown(with event: NSEvent) { dragged = false; window?.makeFirstResponder(self); picked = onPress() }
    override func mouseDragged(with event: NSEvent) { dragged = true; pan(x: event.deltaX, y: -event.deltaY) }
    override func mouseUp(with event: NSEvent) { if !dragged && !picked { toggleZoom(at: convert(event.locationInWindow, from: nil)) } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop(urls)
        return true
    }
}
