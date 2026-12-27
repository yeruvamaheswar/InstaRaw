import AppKit
import InstaRawCore

/// The row of thumbnails. Only the visible ones are decoded.
final class Strip: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var onSelect: (Int) -> Void = { _ in }
    var markFor: (Photo) -> Mark? = { _ in nil }
    var starsFor: (Photo) -> Int = { _ in 0 }
    private let list = QuietCollectionView()
    private var photos: [Photo] = []
    private var current = 0
    private let cache = NSCache<NSString, AnyObject>()
    private let queue = OperationQueue()

    override init(frame: NSRect) {
        super.init(frame: frame)
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        cache.countLimit = 1500
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: 96, height: 64)
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        list.collectionViewLayout = layout
        list.dataSource = self
        list.delegate = self
        list.isSelectable = true
        list.backgroundColors = [NSColor(white: 0.08, alpha: 1)]
        list.register(Cell.self, forItemWithIdentifier: Cell.id)
        documentView = list
        hasHorizontalScroller = true
        scrollerStyle = .overlay
        drawsBackground = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func load(_ photos: [Photo]) {
        queue.cancelAllOperations()
        cache.removeAllObjects()
        self.photos = photos
        current = 0
        list.reloadData()
    }

    /// The same folder with photos removed or put back. Thumbnails already made are kept.
    func update(_ photos: [Photo], current: Int) {
        self.photos = photos
        self.current = current
        list.reloadData()
    }

    func select(_ index: Int) {
        let old = current
        current = index
        refresh(old)
        refresh(index)
        list.scrollToItems(at: [IndexPath(item: index, section: 0)], scrollPosition: .centeredHorizontally)
    }

    func refresh(_ index: Int) {
        guard photos.indices.contains(index), let cell = list.item(at: IndexPath(item: index, section: 0)) as? Cell else { return }
        cell.style(current: index == current, mark: markFor(photos[index]), stars: starsFor(photos[index]))
    }

    func refreshAll() { list.indexPathsForVisibleItems().forEach { refresh($0.item) } }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { photos.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = view.makeItem(withIdentifier: Cell.id, for: path) as! Cell
        // The key has the file's date, so another card at the same path never shows old thumbnails.
        let photo = photos[path.item], key = photo.key as NSString
        cell.photo = photo
        cell.style(current: path.item == current, mark: markFor(photo), stars: starsFor(photo))
        cell.picture.contents = cache.object(forKey: key)
        cell.view.setAccessibilityLabel(photo.name)
        guard cell.picture.contents == nil else { return cell }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak cell, weak operation] in
            guard operation?.isCancelled == false, let image = autoreleasepool(invoking: { Decoder.preview(photo.url, maxPixels: 200)?.contents as AnyObject? }) else { return }
            self?.cache.setObject(image, forKey: key)
            DispatchQueue.main.async { if cell?.photo == photo { cell?.picture.contents = image } }
        }
        cell.operation = operation
        queue.addOperation(operation)
        return cell
    }

    func collectionView(_ view: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
        (item as? Cell)?.operation?.cancel()
    }

    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        guard let path = paths.first else { return }
        view.deselectItems(at: paths)
        onSelect(path.item)
    }
}

/// Leaves the keyboard with the photo.
private final class QuietCollectionView: NSCollectionView {
    override var acceptsFirstResponder: Bool { false }
}

private final class Cell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photo")
    var photo: Photo?
    weak var operation: Operation?
    let picture = CALayer()
    private let badge = NSTextField(labelWithString: "")
    private let rating = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 96, height: 64))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        view.layer?.borderColor = NSColor.white.cgColor
        picture.frame = view.bounds
        picture.contentsGravity = .resizeAspect
        picture.actions = ["contents": NSNull(), "opacity": NSNull()]
        view.layer?.addSublayer(picture)
        badge.frame = NSRect(x: 5, y: 42, width: 24, height: 18)
        badge.font = .boldSystemFont(ofSize: 14)
        rating.frame = NSRect(x: 3, y: 1, width: 90, height: 15)
        rating.font = .boldSystemFont(ofSize: 11)
        rating.textColor = .systemYellow
        for label in [badge, rating] {
            label.shadow = { let s = NSShadow(); s.shadowColor = .black; s.shadowBlurRadius = 3; return s }()
            view.addSubview(label)
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        operation?.cancel()
        photo = nil
        picture.contents = nil
    }

    func style(current: Bool, mark: Mark?, stars: Int) {
        view.layer?.borderWidth = current ? 2 : 0
        picture.opacity = mark == .reject ? 0.35 : 1
        badge.stringValue = mark == .keep ? "✓" : mark == .reject ? "✕" : ""
        rating.stringValue = String(repeating: "★", count: stars)
        badge.textColor = mark == .keep ? .systemGreen : .systemRed
    }
}
