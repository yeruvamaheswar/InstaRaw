import AppKit
import InstaRawCore

/// The left side: cards and disks, recent folders, and the folders on this Mac. A folder is read only when it is unfolded.
final class FoldersPanel: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private final class Node {
        let title: String, url: URL?, icon: String, canUnfold: Bool
        /// nil until the folder has been read.
        var children: [Node]?
        var reading = false
        init(_ title: String, url: URL? = nil, icon: String = "folder", canUnfold: Bool = false, children: [Node]? = nil) {
            self.title = title; self.url = url; self.icon = icon; self.canUnfold = canUnfold; self.children = children
        }
    }

    static let width: CGFloat = 210
    var onOpen: (URL) -> Void = { _ in }
    /// The folder whose photos are listed.
    var opened: URL? { didSet { if opened != oldValue { redraw() } } }
    private let list = QuietOutlineView()
    private let diskQueue = DispatchQueue(label: "disks", qos: .userInitiated)
    private let disks = Node("Cards and Disks", children: []), recent = Node("Recent", children: []), places = Node("Folders", children: [])
    private var sections: [Node] { [disks, recent, places].filter { $0.children?.isEmpty == false } }
    private var recentPaths = UserDefaults.standard.stringArray(forKey: "recentFolders") ?? []

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        let column = NSTableColumn(identifier: .init("folder"))
        list.addTableColumn(column)
        list.outlineTableColumn = column
        list.headerView = nil
        list.style = .sourceList
        list.backgroundColor = .clear
        list.selectionHighlightStyle = .none
        list.floatsGroupRows = false
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(clicked)
        let menu = NSMenu()
        menu.delegate = self
        list.menu = menu
        documentView = list

        let fm = FileManager.default
        places.children = [(FileManager.SearchPathDirectory.picturesDirectory, "photo.on.rectangle"), (.desktopDirectory, "menubar.dock.rectangle"), (.documentDirectory, "doc"), (.downloadsDirectory, "arrow.down.circle")]
            .compactMap { place, icon in fm.urls(for: place, in: .userDomainMask).first.map { Node(fm.displayName(atPath: $0.path), url: $0, icon: icon, canUnfold: true) } }
        listRecent()
        listDisks()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(disksChanged(_:)), name: name, object: nil)
        }
        reload()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// A folder opened before keeps its place, so the list does not jump under the pointer.
    func remember(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        // Cards have their own section.
        guard folder.deletingLastPathComponent().path != "/Volumes", path != "/", !recentPaths.contains(path) else { return }
        setRecent(Array(([path] + recentPaths).prefix(8)))
    }

    private func setRecent(_ paths: [String]) {
        recentPaths = paths
        UserDefaults.standard.set(paths, forKey: "recentFolders")
        listRecent()
        reload()
    }

    /// The folders are not looked up here: one may be on a disk that is slow or not connected.
    private func listRecent() {
        recent.children = recentPaths.map { Node(($0 as NSString).lastPathComponent, url: URL(fileURLWithPath: $0, isDirectory: true), icon: "clock") }
    }

    /// Off the main thread, because a slow disk must not hold up the window. One at a time, so the newest list is the last.
    private func listDisks() {
        diskQueue.async {
            let found = Self.findDisks()
            DispatchQueue.main.async { self.disks.children = found; self.reload() }
        }
    }

    private static func findDisks() -> [Node] {
        let keys: [URLResourceKey] = [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsRootFileSystemKey, .volumeLocalizedNameKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        return volumes.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsRootFileSystem != true,
                  values.volumeIsRemovable == true || values.volumeIsEjectable == true else { return nil }
            return Node(values.volumeLocalizedName ?? url.lastPathComponent, url: url, icon: "sdcard", canUnfold: true)
        }
    }

    @objc private func disksChanged(_ change: Notification) {
        // The next card can have the same name, so a click on it opens it from the start.
        if change.name == NSWorkspace.didUnmountNotification, let gone = change.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, let opened,
           (opened.path + "/").hasPrefix(gone.path + "/") { self.opened = nil }
        listDisks()
    }

    private func reload() {
        list.reloadData()
        sections.forEach { list.expandItem($0) }
    }

    private func redraw() { list.reloadData(forRowIndexes: IndexSet(integersIn: 0..<list.numberOfRows), columnIndexes: [0]) }

    @objc private func clicked() {
        guard let node = list.item(atRow: list.clickedRow) as? Node, let url = node.url else { return }
        onOpen(url)
    }

    // MARK: Menu of a recent folder

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let node = list.item(atRow: list.clickedRow) as? Node, let url = node.url else { return }
        let show = NSMenuItem(title: "Show in Finder", action: #selector(reveal), keyEquivalent: "")
        show.target = self
        show.representedObject = url
        menu.addItem(show)
        guard recent.children?.contains(where: { $0 === node }) == true else { return }
        let forget = NSMenuItem(title: "Remove from Recent", action: #selector(forget), keyEquivalent: "")
        forget.target = self
        forget.representedObject = url
        menu.addItem(forget)
    }

    @objc private func reveal(_ item: NSMenuItem) { if let url = item.representedObject as? URL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    @objc private func forget(_ item: NSMenuItem) { if let url = item.representedObject as? URL { setRecent(recentPaths.filter { $0 != url.path }) } }

    // MARK: List

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? sections.count : (item as? Node)?.children?.count ?? 0 }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { item == nil ? sections[index] : (item as! Node).children![index] }
    func outlineView(_ view: NSOutlineView, isGroupItem item: Any) -> Bool { sections.contains { $0 === item as? Node } }
    func outlineView(_ view: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        return node.children.map { !$0.isEmpty } ?? node.canUnfold
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.children == nil, !node.reading, let url = node.url else { return }
        node.reading = true
        // Off the main thread: macOS may ask for permission first, and a disk may be slow.
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Result { try Library.folders(in: url) }
            DispatchQueue.main.async {
                node.reading = false
                switch found {
                case .success(let folders): node.children = folders.map { Node($0.lastPathComponent, url: $0, canUnfold: true) }
                case .failure: node.children = [Node("Cannot be read", icon: "exclamationmark.triangle")]
                }
                self.list.reloadItem(node, reloadChildren: true)
            }
        }
    }

    /// Folding a folder forgets what was in it, so unfolding reads it again.
    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node, node.canUnfold else { return }
        node.children = nil
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let isSection = sections.contains { $0 === node }, id = NSUserInterfaceItemIdentifier(isSection ? "section" : "folder")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.cell(id, hasIcon: !isSection)
        let isOpened = node.url != nil && node.url?.standardizedFileURL.path == opened?.standardizedFileURL.path
        cell.textField?.stringValue = node.title
        cell.toolTip = node.url?.path
        guard !isSection else { return cell }
        cell.textField?.font = .systemFont(ofSize: 13, weight: isOpened ? .semibold : .regular)
        cell.textField?.textColor = isOpened ? .controlAccentColor : .labelColor
        cell.imageView?.image = NSImage(systemSymbolName: node.icon, accessibilityDescription: nil)
        return cell
    }

    private static func cell(_ id: NSUserInterfaceItemIdentifier, hasIcon: Bool) -> NSTableCellView {
        let cell = NSTableCellView(), text = NSTextField(labelWithString: "")
        cell.identifier = id
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        var before = cell.leadingAnchor
        if hasIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor), icon.widthAnchor.constraint(equalToConstant: 18), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            before = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: before, constant: hasIcon ? 6 : 0),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// Leaves the keyboard with the photo.
private final class QuietOutlineView: NSOutlineView {
    override var acceptsFirstResponder: Bool { false }
}
