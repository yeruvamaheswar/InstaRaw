import AppKit
import InstaRawCore

/// The row of thumbnails. Only the visible ones are decoded.
final class Strip: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    static let height: CGFloat = 74
    var onSelect: (Int) -> Void = { _ in }
    var markFor: (Photo) -> Mark? = { _ in nil }
    var starsFor: (Photo) -> Int = { _ in 0 }
    private let list = QuietCollectionView()
    private var photos: [Photo] = []
    /// One thumbnail each: a burst or a single photo.
    private var stacks: [Range<Int>] = []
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

    func load(_ photos: [Photo], stacks: [Range<Int>]) {
        queue.cancelAllOperations()
        cache.removeAllObjects()
        self.photos = photos
        self.stacks = stacks
        current = 0
        list.reloadData()
    }

    /// The same folder with photos removed or put back. Thumbnails already made are kept.
    func update(_ photos: [Photo], stacks: [Range<Int>], current: Int) {
        self.photos = photos
        self.stacks = stacks
        self.current = current
        list.reloadData()
    }

    func select(_ index: Int) {
        let old = current
        current = index
        refresh(old)
        refresh(index)
        guard let item = item(of: index) else { return }
        list.scrollToItems(at: [IndexPath(item: item, section: 0)], scrollPosition: .centeredHorizontally)
    }

    private func item(of index: Int) -> Int? { stacks.firstIndex { $0.contains(index) } }

    func refresh(_ index: Int) {
        guard let item = item(of: index), let cell = list.item(at: IndexPath(item: item, section: 0)) as? Cell else { return }
        fill(cell, item)
    }

    func refreshAll() {
        for path in list.indexPathsForVisibleItems() { if let cell = list.item(at: path) as? Cell { fill(cell, path.item) } }
    }

    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { stacks.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = view.makeItem(withIdentifier: Cell.id, for: path) as! Cell
        fill(cell, path.item)
        return cell
    }

    /// A burst shows the photo you are on, or its first one. It counts as kept when one of its photos is, and as rejected when all are.
    private func fill(_ cell: Cell, _ item: Int) {
        guard stacks.indices.contains(item) else { return }
        let stack = stacks[item], isCurrent = stack.contains(current), marks = stack.map { markFor(photos[$0]) }
        let mark: Mark? = marks.contains(.keep) ? .keep : marks.allSatisfy { $0 == .reject } ? .reject : nil
        cell.style(current: isCurrent, mark: mark, stars: stack.map { starsFor(photos[$0]) }.max() ?? 0, count: stack.count)
        // The key has the file's date, so another card at the same path never shows old thumbnails.
        let photo = photos[isCurrent ? current : stack.lowerBound], key = photo.key as NSString
        guard cell.photo != photo else { return }
        cell.operation?.cancel()
        cell.photo = photo
        cell.picture.contents = cache.object(forKey: key)
        cell.view.setAccessibilityLabel(stack.count > 1 ? "\(photo.name), burst of \(stack.count)" : photo.name)
        guard cell.picture.contents == nil else { return }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak cell, weak operation] in
            guard operation?.isCancelled == false, let image = autoreleasepool(invoking: { Decoder.preview(photo.url, maxPixels: 200)?.contents as AnyObject? }) else { return }
            self?.cache.setObject(image, forKey: key)
            DispatchQueue.main.async { if cell?.photo == photo { cell?.picture.contents = image } }
        }
        cell.operation = operation
        queue.addOperation(operation)
    }

    func collectionView(_ view: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) {
        (item as? Cell)?.operation?.cancel()
    }

    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        guard let path = paths.first, stacks.indices.contains(path.item) else { return }
        view.deselectItems(at: paths)
        let stack = stacks[path.item]
        onSelect(stack.contains(current) ? current : stack.lowerBound)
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
    private let counter = NSTextField(labelWithString: "")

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
        counter.frame = NSRect(x: 60, y: 45, width: 33, height: 16)
        counter.font = .boldSystemFont(ofSize: 11)
        counter.textColor = .white
        counter.alignment = .right
        for label in [badge, rating, counter] {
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

    func style(current: Bool, mark: Mark?, stars: Int, count: Int) {
        counter.stringValue = count > 1 ? "❐ \(count)" : ""
        view.layer?.borderWidth = current ? 2 : 0
        picture.opacity = mark == .reject ? 0.35 : 1
        badge.stringValue = mark == .keep ? "✓" : mark == .reject ? "✕" : ""
        rating.stringValue = String(repeating: "★", count: stars)
        badge.textColor = mark == .keep ? .systemGreen : .systemRed
    }
}
