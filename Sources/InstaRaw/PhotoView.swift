import AppKit
import InstaRawCore

/// Draws one photo: fitted to the window, or at 100% with panning.
final class PhotoView: NSView {
    var onKey: (NSEvent) -> Bool = { _ in false }
    var onZoom: () -> Void = {}
    var onDrop: ([URL]) -> Void = { _ in }
    private(set) var zoomed = false
    private(set) var picture: DecodedPhoto?
    /// The point of the photo at the middle of the view, 0 to 1. It stays put between photos, to compare focus.
    private var center = CGPoint(x: 0.5, y: 0.5)
    private var dragged = false
    private let photoLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        layer?.masksToBounds = true
        layer?.addSublayer(photoLayer)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
    override func layout() { super.layout(); place() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); place() }

    func show(_ picture: DecodedPhoto?, committed: @escaping () -> Void = {}) {
        self.picture = picture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(committed)
        photoLayer.contents = picture?.contents
        place()
        CATransaction.commit()
    }

    func toggleZoom(at point: CGPoint? = nil) {
        guard picture != nil else { return }
        if !zoomed, let point, photoLayer.frame.contains(point) {
            center = CGPoint(x: (point.x - photoLayer.frame.minX) / photoLayer.frame.width, y: (point.y - photoLayer.frame.minY) / photoLayer.frame.height)
        }
        zoomed.toggle()
        place()
        onZoom()
    }

    private func place() {
        guard let picture, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let pixel = window?.backingScaleFactor ?? 2
        let actual = CGSize(width: picture.fullSize.width / pixel, height: picture.fullSize.height / pixel)
        guard zoomed else {
            let scale = min(bounds.width / actual.width, bounds.height / actual.height, 1)
            let size = CGSize(width: actual.width * scale, height: actual.height * scale)
            photoLayer.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            return
        }
        center.x = clamp(center.x, view: bounds.width, photo: actual.width)
        center.y = clamp(center.y, view: bounds.height, photo: actual.height)
        let x = bounds.midX - center.x * actual.width, y = bounds.midY - center.y * actual.height
        photoLayer.frame = CGRect(x: (x * pixel).rounded() / pixel, y: (y * pixel).rounded() / pixel, width: actual.width, height: actual.height)
    }

    /// Stops panning at the photo's edge. A side smaller than the view stays centered.
    private func clamp(_ value: CGFloat, view: CGFloat, photo: CGFloat) -> CGFloat {
        let half = view / photo / 2
        return half >= 0.5 ? 0.5 : min(max(value, half), 1 - half)
    }

    private func pan(x: CGFloat, y: CGFloat) {
        guard zoomed else { return }
        center.x -= x / photoLayer.frame.width
        center.y -= y / photoLayer.frame.height
        place()
    }

    override func scrollWheel(with event: NSEvent) { pan(x: event.scrollingDeltaX, y: -event.scrollingDeltaY) }
    override func mouseDown(with event: NSEvent) { dragged = false; window?.makeFirstResponder(self) }
    override func mouseDragged(with event: NSEvent) { dragged = true; pan(x: event.deltaX, y: -event.deltaY) }
    override func mouseUp(with event: NSEvent) { if !dragged { toggleZoom(at: convert(event.locationInWindow, from: nil)) } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop(urls)
        return true
    }
}
