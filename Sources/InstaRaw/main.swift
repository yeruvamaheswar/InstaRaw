import AppKit
import InstaRawCore
import os
import UniformTypeIdentifiers

private let log = Logger(subsystem: "io.github.yeruvamaheswar.instaraw", category: "viewer")

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let area = PaneArea()
    private let strip = Strip()
    private let folders = FoldersPanel(), tools = ToolsPanel()
    private var foldersWidth: NSLayoutConstraint!, toolsWidth: NSLayoutConstraint!
    private var showsFolders = !UserDefaults.standard.bool(forKey: "hideFolders"), showsTools = !UserDefaults.standard.bool(forKey: "hideTools"), showsStrip = !UserDefaults.standard.bool(forKey: "hideStrip")
    private var stripBottom: NSLayoutConstraint!
    /// In the title bar, one for each bar.
    private var barButtons: [(command: Command, button: NSButton)] = []
    private var keySheet: KeySheet?
    private var tour: Tour?
    private var tally = (kept: 0, rejected: 0, starred: 0)
    private var details: (photo: Photo, lines: [String])?
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")

    private var photos: [Photo] = []
    private var index = 0
    /// The list as single photos, or with each burst as one step.
    private var stacks: [Range<Int>] = []
    private var times: [String: TimeInterval?] = [:]
    private var readingTimes = false
    private var grouped = UserDefaults.standard.bool(forKey: "groupBursts")
    private var step = 1
    private var loader: Loader?
    private var marks: Marks?
    /// Stars read from .xmp files. A photo that is missing here has not been read yet.
    private var stars: [Photo: Int] = [:]
    private var openCount = 0
    private var copying: String?
    private var quitting = false
    /// How many photos are side by side, and the first of them.
    private var side = 1, start = 0
    private var check: Check?
    private let checkQueue = DispatchQueue(label: "check", qos: .userInitiated)
    /// Which files belong in the list, so a photo put back from the Trash returns to it.
    private var belongs: (URL) -> Bool = { _ in false }
    private var withSubfolders = false
    /// Counts deletes and undos. A folder scan that overlaps one is out of date.
    private var fileChanges = 0
    private var changingDefault = false
    private var sent: [URL] = []
    private var sentAt: TimeInterval = 0
    private static let welcome = "Open a photo, folder or camera card with ⌘O, or drop one here."
    private var trashed: [[Trash.Moved]] = []
    private var trashing = 0
    /// Folder scans, deletes and undos run one at a time, so a scan never sees a delete half done.
    private let fileQueue = DispatchQueue(label: "files", qos: .userInitiated)
    private var notice: String?
    private var noticeCount = 0
    /// When the last move was asked for, until its photo is on screen.
    private var askedAt: TimeInterval?

    // MARK: Start and quit

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        // Before any photo opens, so the first one already shows its mark.
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            marks = try Marks(file: support.appendingPathComponent("InstaRaw/marks.json"))
        } catch { DispatchQueue.main.async { self.alert("Saved marks cannot be read, so marking is off.", error) } }
        strip.markFor = { [weak self] in self?.marks?[$0] }
        strip.starsFor = { [weak self] in self?.stars[$0] ?? 0 }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if photos.isEmpty && openCount == 0 { say(Self.welcome) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(area.panes[0])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The app stays ready after its window closes, so the next photo opens at once. It keeps no pictures in memory.
    func windowWillClose(_ notification: Notification) {
        closePhotos(Self.welcome)
        // Wait for the last decodes to end before their memory is given back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.photos.isEmpty { Decoder.freeMemory() } }
    }

    private func closePhotos(_ reason: String) {
        openCount += 1
        tour?.end()
        closeKeys()
        folders.opened = nil
        belongs = { _ in false }
        clear()
        window.title = "InstaRaw"
        say(reason)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    /// A copy or delete in progress finishes before the app quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard copying != nil || trashing > 0 else { return .terminateNow }
        quitting = true
        return .terminateLater
    }
    /// macOS sends one selection in several parts, one for each photo type. Parts that arrive together are joined.
    func application(_ application: NSApplication, open urls: [URL]) {
        let now = ProcessInfo.processInfo.systemUptime
        sent = now - sentAt < 0.3 ? sent + urls.filter { !sent.contains($0) } : urls
        sentAt = now
        open(sent)
    }

    // MARK: Open

    private func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose photos, a folder or a camera card"
        if panel.runModal() == .OK { open(panel.urls) }
    }

    /// A folder opens with its subfolders. One photo opens with the photos beside it. Several photos open as they are.
    private func open(_ urls: [URL]) {
        guard let url = urls.first else { return }
        window.makeKeyAndOrderFront(nil)
        openCount += 1
        let picked = urls.filter(Library.isPhoto).compactMap(Library.photo)
        if picked.count > 1 {
            let paths = Set(picked.map { $0.url.resolvingSymlinksInPath().path })
            folders.opened = nil
            belongs = { paths.contains($0.resolvingSymlinksInPath().path) }
            withSubfolders = false
            show(Library.sorted(picked), title: "\(picked.count) photos")
        } else if let photo = picked.first { open(photo) } else {
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            open(folder: isFolder ? url : url.deletingLastPathComponent(), recursive: isFolder)
        }
    }

    private func open(folder: URL, recursive: Bool) {
        if photos.isEmpty { say("Looking for photos…") }
        scan(folder, recursive: recursive) { result in
            switch result {
            case .success(let found):
                self.nowIn(folder, recursive: recursive)
                self.show(found, title: folder.lastPathComponent)
                if recursive { self.folders.remember(folder) }
                if !found.isEmpty && !UserDefaults.standard.bool(forKey: "tourSeen") { self.startTour() }
            case .failure(let error):
                if self.photos.isEmpty { self.say(Self.welcome) }
                self.alert("\(folder.lastPathComponent) cannot be opened.", error)
            }
        }
    }

    /// The open folder was clicked again. The photo stays on screen, unless other files now have the same names, as on another card.
    private func reread(_ folder: URL) {
        scan(folder, recursive: true) { result in
            switch result {
            case .success(let found):
                let keys = Dictionary(self.photos.map { ($0.url, $0.key) }) { first, _ in first }
                let replaced = found.contains { photo in keys[photo.url].map { $0 != photo.key } ?? false }
                if found.isEmpty || replaced { self.show(found, title: folder.lastPathComponent) }
                else if found != self.photos { self.change(found, current: self.current) }
            case .failure(let error): self.alert("\(folder.lastPathComponent) cannot be opened.", error)
            }
        }
    }

    /// Shows the photo at once, then lists the photos beside it.
    private func open(_ photo: Photo) {
        let folder = photo.url.deletingLastPathComponent()
        if let listed = photos.firstIndex(where: { $0.key == photo.key && same($0.url, photo.url) }) {
            go(to: listed, askedAt: ProcessInfo.processInfo.systemUptime)
            // The folder above is open, and its longer list stays.
            if withSubfolders { return }
            window.title = folder.lastPathComponent
        } else {
            show([photo], title: folder.lastPathComponent)
        }
        nowIn(folder, recursive: false)
        scan(folder, recursive: false) { result in
            guard case .success(var found) = result else { return self.tell("Only this photo is listed, the folder cannot be read") }
            // The list keeps the photo as it was opened, so it is not decoded again.
            if let place = found.firstIndex(where: { same($0.url, photo.url) }), found[place].key == photo.key { found[place] = Photo(url: photo.url, key: photo.key) }
            if found != self.photos { self.change(found, current: self.current) }
        }
    }

    private func nowIn(_ folder: URL, recursive: Bool) {
        belongs = { Library.contains($0, in: folder, recursive: recursive) }
        withSubfolders = recursive
        folders.opened = folder
    }

    /// The answer is dropped when something else was opened in the meantime, and read again after a delete or undo.
    private func scan(_ folder: URL, recursive: Bool, done: @escaping (Result<[Photo], Error>) -> Void) {
        let count = openCount, changes = fileChanges
        fileQueue.async {
            let result = Result { try Library.scan(folder, recursive: recursive) }
            DispatchQueue.main.async {
                guard count == self.openCount else { return }
                guard changes == self.fileChanges else { return self.scan(folder, recursive: recursive, done: done) }
                if case .success(let found) = result { log.notice("listed a folder with \(found.count) photos") }
                done(result)
            }
        }
    }

    private func clear() {
        loader?.stop()
        loader = nil
        photos = []
        stars = [:]
        times = [:]
        readingTimes = false
        stacks = []
        index = 0
        side = 1
        slide()
        step = 1
        strip.load([], stacks: [])
        area.panes.forEach { $0.show(nil) }
        nameLabel.stringValue = ""
        stateLabel.stringValue = ""
        recount()
    }

    private func show(_ found: [Photo], title: String) {
        clear()
        window.title = title
        guard !found.isEmpty else { return say("No photos in \(title).") }
        say(nil)
        photos = found
        recount()
        let loader = Loader(photos: found)
        loader.onLoad = { [weak self] url in if let self, self.visible.contains(where: { self.photos[$0].url == url }) { self.display() } }
        self.loader = loader
        regroup()
        strip.load(found, stacks: stacks)
        readStars()
        go(to: 0, askedAt: ProcessInfo.processInfo.systemUptime)
    }

    // MARK: Move and display

    private var visible: Range<Int> { start..<min(start + side, photos.count) }
    private var photoView: PhotoView { area.panes[index - start] }

    /// Keeps the current photo among those on screen. The others move only when they must.
    private func slide() {
        start = max(0, min(min(max(start, index - side + 1), index), photos.count - side))
        area.count = max(1, visible.count)
    }

    /// Side by side with the photos that follow: 2, 3, 4, then alone again.
    private func compare(_ count: Int) {
        guard !photos.isEmpty else { return }
        side = count > min(PaneArea.most, photos.count) ? 1 : count
        start = index
        slide()
        if side == 1 { window.makeFirstResponder(area.panes[0]) }
        go(to: index, askedAt: ProcessInfo.processInfo.systemUptime)
    }

    private var current: Photo? { photos.indices.contains(index) ? photos[index] : nil }

    /// The photos to prepare next, when they are not simply the nearest ones.
    private var nearest: [Int]? {
        if side > 1 { return Array(visible) + [step > 0 ? visible.upperBound : start - 1] }
        guard grouped, let here = stacks.firstIndex(where: { $0.contains(index) }) else { return nil }
        return [here + step, here + 2 * step, here - step].filter(stacks.indices.contains).map { stacks[$0].lowerBound } + [index + 1]
    }

    /// Left and right. A burst is one step, except side by side.
    private func move(_ direction: Int, askedAt: TimeInterval) {
        guard grouped, side == 1, let here = stacks.firstIndex(where: { $0.contains(index) }) else { return go(to: index + direction, askedAt: askedAt) }
        if stacks.indices.contains(here + direction) { go(to: stacks[here + direction].lowerBound, askedAt: askedAt) }
    }

    /// Splits the list into bursts. The times of new photos are read first, in the background.
    private func regroup() {
        stacks = grouped ? Bursts.stacks(photos, times: times.compactMapValues { $0 }) : photos.indices.map { $0..<$0 + 1 }
        let unread = grouped ? photos.filter { times[$0.key] == nil } : [], loader = loader
        guard !unread.isEmpty, !readingTimes else { return }
        readingTimes = true
        DispatchQueue.global(qos: .utility).async {
            var found = [TimeInterval?](repeating: nil, count: unread.count)
            found.withUnsafeMutableBufferPointer { found in
                let found = found
                DispatchQueue.concurrentPerform(iterations: unread.count) { place in found[place] = autoreleasepool { Bursts.time(of: unread[place]) } }
            }
            DispatchQueue.main.async {
                guard loader === self.loader else { return }
                self.readingTimes = false
                for (photo, time) in zip(unread, found) { self.times.updateValue(time, forKey: photo.key) }
                self.regroup()
                self.strip.update(self.photos, stacks: self.stacks, current: self.index)
                self.strip.select(self.index)
                self.display()
                let bursts = self.stacks.filter { $0.count > 1 }.count
                log.notice("found \(bursts) bursts")
                if self.grouped { self.tell(bursts == 0 ? "No bursts here" : "Bursts are one step, ↑ ↓ look inside") }
            }
        }
    }

    private func toggleBursts() {
        grouped.toggle()
        UserDefaults.standard.set(grouped, forKey: "groupBursts")
        regroup()
        strip.update(photos, stacks: stacks, current: index)
        strip.select(index)
        display()
        tell(grouped ? readingTimes ? "Finding bursts…" : "Bursts are one step, ↑ ↓ look inside" : "Bursts are off")
    }

    private func go(to target: Int, askedAt: TimeInterval) {
        guard photos.indices.contains(target), let loader else { return }
        let url = photos[target].url
        if target != index { step = target > index ? 1 : -1 }
        index = target
        slide()
        self.askedAt = askedAt
        if let screen = window.screen { loader.screenPixels = max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor }
        display()
        // The photo reaches the screen first. Preloading and the thumbnails follow, and are skipped if another move came in.
        DispatchQueue.main.async {
            guard self.loader === loader, self.current?.url == url else { return }
            loader.focus(self.index, step: self.step, full: self.nearest)
            self.strip.select(self.index)
            self.readDetails()
        }
        // Leave the last photo up for a moment instead of flashing black, but never long enough to mark the wrong one.
        if visible.contains(where: { loader.best($0) == nil }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard self.current?.url == url else { return }
                for (place, pane) in zip(self.visible, self.area.panes) where pane.url != self.photos[place].url { pane.show(nil) }
            }
        }
    }

    private func display() {
        guard current != nil else { return }
        let burst = stacks.first { $0.contains(index) && $0.count > 1 }.map { "    Burst \(index - $0.lowerBound + 1) of \($0.count)" }
        nameLabel.stringValue = "\(photos[index].name)    \(index + 1) of \(photos.count)\(burst ?? "")"
        for (place, pane) in zip(visible, area.panes) { display(place, in: pane) }
        updateState()
    }

    private func display(_ place: Int, in pane: PhotoView) {
        guard let loader else { return }
        let photo = photos[place], error = loader.error(place), isCurrent = place == index
        if let best = loader.best(place, scale: pane.viewport.scale) {
            if isCurrent { say(nil) }
            let asked = isCurrent ? askedAt : nil
            if isCurrent { askedAt = nil }
            pane.show(best.picture, of: photo.url) {
                guard let asked else { return }
                let ms = (ProcessInfo.processInfo.systemUptime - asked) * 1000
                log.notice("shown \(photo.name, privacy: .public) as \(best.quality.rawValue) in \(ms, format: .fixed(precision: 1), privacy: .public) ms")
            }
        } else if let error {
            if isCurrent { askedAt = nil }
            pane.show(nil, of: photo.url)
            // Side by side, the photo's own caption says it.
            say(side == 1 ? error.localizedDescription : nil)
            log.error("cannot read \(photo.name, privacy: .public)")
        }
        pane.setAccessibilityLabel(photo.name)
        drawCheck(place, in: pane)
    }

    /// Checks the full picture. Until it is ready there is nothing over the photo.
    private func drawCheck(_ place: Int, in pane: PhotoView) {
        guard let loader, let check, let best = loader.best(place, scale: .infinity), best.quality == .full else {
            if pane.checked != nil { pane.show(check: nil, for: nil) }
            return
        }
        let id = "\(check) \(photos[place].url.path) \(photos[place].key)", pixels = loader.screenPixels
        guard pane.checked != id else { return }
        pane.show(check: nil, for: id)
        checkQueue.async {
            let layer = autoreleasepool { check.layer(for: best.picture, maxPixels: pixels) }
            DispatchQueue.main.async { if pane.checked == id { pane.show(check: layer, for: id) } }
        }
    }

    private func toggle(_ wanted: Check) {
        check = check == wanted ? nil : wanted
        display()
    }

    private var shown: URL? { photoView.url }

    /// The mark and stars of a photo, as text.
    private func verdict(_ photo: Photo) -> [String] {
        var parts: [String] = []
        switch marks?[photo] {
        case .keep: parts.append("✓ Keep")
        case .reject: parts.append("✕ Reject")
        case nil: break
        }
        if let count = stars[photo], count > 0 { parts.append(String(repeating: "★", count: count)) }
        return parts
    }

    private func updateState() {
        updateTools()
        guard let loader, photos.indices.contains(index) else { return }
        var parts: [String] = []
        if let copying { parts.append(copying) }
        if let notice { parts.append(notice) }
        if let best = loader.best(index, scale: photoView.viewport.scale) {
            let kind = photos[index].url.pathExtension.uppercased(), percent = "\(Int((photoView.shownScale * 100).rounded()))%"
            if loader.error(index) != nil { parts.append("Preview only, \(kind) cannot be read") }
            else if photoView.zoomed { parts.append(best.quality == .preview ? "Loading \(percent)…" : percent) }
            else if Library.isRAW(photos[index].url) { parts.append(best.quality == .preview ? "Preview" : "RAW") }
            else { parts.append(kind) }
        }
        switch check {
        case .focus: parts.append("Green is sharp")
        case .exposure: parts.append("Red is blown out, blue is black")
        case nil: break
        }
        parts += verdict(photos[index])
        for (place, pane) in zip(visible, area.panes) {
            let problem = loader.error(place) != nil && loader.best(place) == nil ? ["cannot be read"] : []
            pane.label(side == 1 ? nil : ([photos[place].name] + problem + verdict(photos[place])).joined(separator: "    "), isCurrent: place == index)
        }
        stateLabel.stringValue = parts.joined(separator: "    ")
    }

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if keySheet != nil {
            if ["?", "/", "\u{1b}"].contains(event.charactersIgnoringModifiers), !event.isARepeat { closeKeys() }
            return true
        }
        switch event.specialKey {
        case .rightArrow?: move(1, askedAt: event.timestamp); return true
        case .leftArrow?: move(-1, askedAt: event.timestamp); return true
        case .downArrow?: go(to: index + 1, askedAt: event.timestamp); return true
        case .upArrow?: go(to: index - 1, askedAt: event.timestamp); return true
        case .home?: go(to: 0, askedAt: event.timestamp); return true
        case .end?: go(to: photos.count - 1, askedAt: event.timestamp); return true
        default: break
        }
        if event.specialKey == .deleteForward {
            if !event.isARepeat { run(.trash, byKey: true) }
            return true
        }
        guard let text = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if text == "\r", let tour { tour.next(); return true }
        if text == "\u{1b}", let tour { tour.end(); return true }
        if text.count == 1, let count = Int(text), (0...5).contains(count) {
            if !event.isARepeat { used("stars"); rate(count) }
            return true
        }
        guard let command = Command.typed(text), can(command) || command != .alone else { return false }
        // A held key deletes one photo, not a row of them.
        if !event.isARepeat { run(command, byKey: true) }
        return true
    }

    // MARK: Commands

    @objc private func menuCommand(_ item: NSMenuItem) {
        guard let command = (item.representedObject as? String).flatMap(Command.init) else { return }
        run(command, byKey: NSApp.currentEvent?.type == .keyDown)
    }

    private func run(_ command: Command, byKey: Bool) {
        guard can(command) else { return NSSound.beep() }
        switch command {
        case .open: openFolder()
        case .copyKeepers: copyKeepers()
        case .trashRejects: trashRejects()
        case .undo: undoTrash()
        case .keep: mark(.keep)
        case .reject: mark(.reject)
        case .clear: mark(nil)
        case .trash: trashCurrent()
        case .zoom: photoView.toggleZoom()
        case .compare: compare(side + 1)
        case .alone: compare(1)
        case .focus: toggle(.focus)
        case .exposure: toggle(.exposure)
        case .bursts: toggleBursts()
        case .folders: showBars(folders: !showsFolders, strip: showsStrip, tools: showsTools)
        case .strip: showBars(folders: showsFolders, strip: !showsStrip, tools: showsTools)
        case .tools: showBars(folders: showsFolders, strip: showsStrip, tools: !showsTools)
        case .bars:
            let show = !(showsFolders || showsStrip || showsTools)
            showBars(folders: show, strip: show, tools: show)
        case .keys: if keySheet == nil { openKeys() } else { closeKeys() }
        case .tour: startTour()
        }
        if byKey { used(command.rawValue) } else { hint(command.rawValue, command.key) }
    }

    private func can(_ command: Command) -> Bool {
        // The sheet covers the photo, and nothing happens to a photo that cannot be seen.
        if keySheet != nil { return command == .keys }
        switch command {
        case .open, .folders, .strip, .tools, .bars, .keys: return true
        case .copyKeepers: return copying == nil && trashing == 0 && tally.kept > 0
        case .trashRejects: return copying == nil && tally.rejected > 0
        case .trash: return copying == nil && !photos.isEmpty
        case .undo: return copying == nil && trashing == 0 && !trashed.isEmpty
        case .compare: return photos.count > 1
        case .alone: return side > 1
        case .keep, .reject, .clear, .zoom, .focus, .exposure, .bursts, .tour: return !photos.isEmpty
        }
    }

    private func isOn(_ command: Command) -> Bool {
        switch command {
        case .keep: return current.map { marks?[$0] == .keep } ?? false
        case .reject: return current.map { marks?[$0] == .reject } ?? false
        case .compare: return side > 1
        case .focus: return check == .focus
        case .exposure: return check == .exposure
        case .bursts: return grouped
        case .folders: return showsFolders
        case .strip: return showsStrip
        case .tools: return showsTools
        default: return false
        }
    }

    private func updateTools() {
        guard showsTools else { return }
        let photo = current
        tools.state = ToolsPanel.State(
            enabled: Set(Command.allCases.filter(can)), on: Set(Command.allCases.filter(isOn)),
            stars: photo.flatMap { stars[$0] } ?? 0, canRate: keySheet == nil && photo.map(Sidecar.canRate) ?? false,
            kept: tally.kept, rejected: tally.rejected, starred: tally.starred, total: photos.count,
            details: details.flatMap { $0.photo == photo ? $0.lines : nil } ?? [])
    }

    private func recount() {
        tally = (0, 0, 0)
        for photo in photos {
            switch marks?[photo] {
            case .keep: tally.kept += 1
            case .reject: tally.rejected += 1
            case nil: break
            }
            if stars[photo] ?? 0 > 0 { tally.starred += 1 }
        }
        updateTools()
    }

    /// Reads what the camera wrote, once the user stays on a photo.
    private func readDetails() {
        guard showsTools, let photo = current, details?.photo != photo else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            guard self.current == photo else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let lines = Details.lines(for: photo)
                DispatchQueue.main.async { if self.current == photo { self.details = (photo, lines); self.updateTools() } }
            }
        }
    }

    // MARK: Sides and help

    private func showBars(folders showFolders: Bool, strip showStrip: Bool, tools showTools: Bool, save: Bool = true) {
        tour?.end()
        showsFolders = showFolders
        showsTools = showTools
        showsStrip = showStrip
        if save { for (name, isShown) in [("hideFolders", showFolders), ("hideStrip", showStrip), ("hideTools", showTools)] { UserDefaults.standard.set(!isShown, forKey: name) } }
        placeBars()
        window.contentView?.layoutSubtreeIfNeeded()
        readDetails()
        updateState()
    }

    private func placeBars() {
        folders.isHidden = !showsFolders
        tools.isHidden = !showsTools
        foldersWidth.constant = showsFolders ? FoldersPanel.width : 0
        toolsWidth.constant = showsTools ? ToolsPanel.width : 0
        // A hidden strip waits below the window at its full height, so it keeps its place in the list.
        strip.isHidden = !showsStrip
        stripBottom.constant = showsStrip ? -6 : Strip.height
        updateBarButtons()
    }

    private func updateBarButtons() {
        for (command, button) in barButtons {
            button.isEnabled = can(command)
            button.contentTintColor = isOn(command) ? .controlAccentColor : .secondaryLabelColor
            button.toolTip = "\(isOn(command) ? "Hide" : "Show") \(command.title) (\(command.key))"
            button.setAccessibilityLabel(button.toolTip)
        }
    }

    @objc private func barButton(_ sender: NSButton) {
        if let command = barButtons.first(where: { $0.button === sender })?.command { run(command, byKey: false) }
    }

    private func addBarButtons() {
        barButtons = [(.folders, "sidebar.left"), (.strip, "rectangle.bottomthird.inset.filled"), (.tools, "sidebar.right")].map { command, icon in
            let button = NSButton(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil)!, target: self, action: #selector(barButton))
            button.isBordered = false
            button.refusesFirstResponder = true
            return (command, button)
        }
        let row = NSStackView(views: barButtons.map(\.button))
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 12)
        row.setFrameSize(row.fittingSize)
        let holder = NSTitlebarAccessoryViewController()
        holder.view = row
        holder.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(holder)
    }

    private func openKeys() {
        guard let content = window.contentView else { return }
        tour?.end()
        let sheet = KeySheet(frame: content.bounds)
        sheet.autoresizingMask = [.width, .height]
        sheet.onClose = { [weak self] in self?.closeKeys() }
        content.addSubview(sheet)
        keySheet = sheet
        updateTools()
        updateBarButtons()
    }

    private func closeKeys() {
        keySheet?.removeFromSuperview()
        keySheet = nil
        updateTools()
        updateBarButtons()
    }

    private func startTour() {
        tour?.end()
        // The tips need all the bars. Those that were hidden are hidden again at the end.
        let before = (folders: showsFolders, strip: showsStrip, tools: showsTools)
        showBars(folders: true, strip: true, tools: true, save: false)
        UserDefaults.standard.set(true, forKey: "tourSeen")
        tour = Tour([
            .init(view: folders, edge: .maxX, title: "Pick a shoot", text: "Your cards, recent folders and the folders on this Mac. Click one to see its photos. L hides this side."),
            .init(view: area, edge: .maxY, title: "Look closer", text: "← → go through the photos. Pinch to zoom, or press Space for 100%."),
            .init(view: tools.decide, edge: .minX, title: "Decide", text: "Press P to keep, X to reject, or 1 to 5 for stars. The buttons do the same, and each one shows its key."),
            .init(view: tools.look, edge: .minX, title: "Choose between similar shots", text: "C puts photos side by side. F paints what is sharp in green, so you see who is in focus."),
            .init(view: tools.keysButton, edge: .minX, title: "Forgot a key?", text: "Press ? at any time for the whole list. Tab hides all the bars, and the buttons at the top right hide them one by one."),
        ]) { [weak self] in
            self?.tour = nil
            self?.showBars(folders: before.folders, strip: before.strip, tools: before.tools, save: false)
        }
    }

    /// How often each key was pressed. A button names its key until that key has been used three times.
    private func used(_ name: String) {
        var uses = UserDefaults.standard.dictionary(forKey: "keyUses") as? [String: Int] ?? [:]
        guard uses[name] ?? 0 < 3 else { return }
        uses[name, default: 0] += 1
        UserDefaults.standard.set(uses, forKey: "keyUses")
    }

    private func hint(_ name: String, _ key: String) {
        guard !key.isEmpty, (UserDefaults.standard.dictionary(forKey: "keyUses") as? [String: Int])?[name] ?? 0 < 3 else { return }
        tell("Next time, press \(key)")
    }

    // MARK: Marks and copy

    private func mark(_ mark: Mark?) {
        // Never mark a photo the user cannot see yet.
        guard let marks, let photo = current, shown == photo.url else { return NSSound.beep() }
        do { try marks.set(mark, for: photo) } catch { alert("The mark was not saved.", error) }
        strip.refresh(index)
        recount()
        updateState()
    }

    private func rate(_ count: Int) {
        guard let photo = current, shown == photo.url else { return NSSound.beep() }
        guard Sidecar.canRate(photo) else { return tell("Stars work on camera RAW files only") }
        do { try Sidecar.set(count, for: photo); stars[photo] = count } catch { alert("The stars were not saved.", error) }
        strip.refresh(index)
        recount()
        updateState()
    }

    /// Reads the stars of photos new to the list. Stars given in the meantime win.
    private func readStars() {
        let unread = photos.filter { stars[$0] == nil }, loader = loader
        guard !unread.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Dictionary(unread.map { ($0, Sidecar.stars(for: $0)) }) { first, _ in first }
            DispatchQueue.main.async {
                guard loader === self.loader else { return }
                self.stars.merge(found) { mine, _ in mine }
                self.strip.refreshAll()
                self.recount()
                self.updateState()
            }
        }
    }

    private var keepers: [Photo] { photos.filter { marks?[$0] == .keep } }

    private func copyKeepers() {
        let chosen = keepers
        guard !chosen.isEmpty, copying == nil, trashing == 0 else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy"
        panel.message = "Copy \(chosen.count) keepers to a folder. Existing files are never replaced."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        copying = "Copying…"
        updateState()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Copier.copy(chosen, to: folder) { number in
                DispatchQueue.main.async { self.copying = "Copying \(number) of \(chosen.count)"; self.updateState() }
            }
            DispatchQueue.main.async { self.copyDone(result, folder) }
        }
    }

    private func copyDone(_ result: Copier.Result, _ folder: URL) {
        log.notice("copied \(result.copied), already there \(result.alreadyThere), failed \(result.failed.count)")
        copying = nil
        updateState()
        // A quit that waited for a clean copy goes ahead now. A copy with failures is reported first.
        if quitting && result.failed.isEmpty { return NSApp.reply(toApplicationShouldTerminate: true) }
        let done = NSAlert()
        done.messageText = "Copied \(result.copied) photos to \(folder.lastPathComponent)"
        var lines: [String] = []
        if result.alreadyThere > 0 { lines.append("\(result.alreadyThere) were already there.") }
        if !result.failed.isEmpty {
            done.alertStyle = .warning
            lines.append("\(result.failed.count) failed:")
            lines += result.failed.prefix(5).map { "\($0.name): \($0.error.localizedDescription)" }
        }
        done.informativeText = lines.joined(separator: "\n")
        done.runModal()
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    // MARK: Trash

    private var rejects: [Photo] { photos.filter { marks?[$0] == .reject } }

    private func trashCurrent() {
        // Never delete a photo the user cannot see yet.
        guard let photo = current, shown == photo.url else { return NSSound.beep() }
        trash([photo])
    }

    private func trashRejects() {
        let chosen = rejects
        guard !chosen.isEmpty, copying == nil else { return }
        let question = NSAlert()
        question.messageText = "Move \(chosen.count) rejected \(chosen.count == 1 ? "photo" : "photos") to the Trash?"
        question.informativeText = "This moves the original files. You can undo it with ⌘Z, or put them back from the Trash."
        question.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
        question.addButton(withTitle: "Cancel")
        if question.runModal() == .alertFirstButtonReturn { trash(chosen) }
    }

    /// The photos leave the screen at once and the files move in the background. A photo that could not be moved comes back.
    private func trash(_ chosen: [Photo]) {
        guard copying == nil else { return NSSound.beep() }
        let gone = Set(chosen.map(\.url))
        let next = photos[index...].first { !gone.contains($0.url) } ?? photos[..<index].last { !gone.contains($0.url) }
        trashing += 1
        fileChanges += 1
        change(photos.filter { !gone.contains($0.url) }, current: next)
        fileQueue.async {
            let result = Trash.move(chosen)
            log.notice("moved \(result.moved.count) to the Trash, \(result.failed.count) failed")
            DispatchQueue.main.async {
                self.trashing -= 1
                if !result.moved.isEmpty {
                    self.trashed.append(result.moved)
                    self.tell(result.moved.count == 1 ? "\(result.moved[0].photo.name) moved to Trash, ⌘Z to undo" : "\(result.moved.count) photos moved to Trash, ⌘Z to undo")
                }
                if let first = result.failed.first {
                    self.putBack(result.failed.map(\.photo))
                    self.alert("\(result.failed.count) not moved to the Trash, starting with \(first.photo.name).", first.error)
                }
                if self.quitting && self.trashing == 0 { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
    }

    private func undoTrash() {
        guard copying == nil, trashing == 0, let last = trashed.popLast() else { return NSSound.beep() }
        trashing += 1
        fileChanges += 1
        fileQueue.async {
            let result = Trash.restore(last)
            log.notice("put back \(result.restored.count) from the Trash, \(result.failed.count) failed")
            DispatchQueue.main.async {
                self.trashing -= 1
                if let first = result.restored.first {
                    self.putBack(result.restored)
                    self.tell(result.restored.count == 1 ? "\(first.name) is back" : "\(result.restored.count) photos are back")
                }
                if let first = result.failed.first {
                    self.trashed.append(result.failed.map(\.item))
                    self.alert("\(result.failed.count) not put back, starting with \(first.item.photo.name).", first.error)
                }
                if self.quitting && self.trashing == 0 { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
    }

    /// Lists photos again if they belong to the open folder. Each is read from disk, because its file may have been replaced.
    private func putBack(_ returned: [Photo]) {
        let listed = Set(photos.map(\.url.path))
        let back = returned.filter { !listed.contains($0.url.path) && belongs($0.url) }
            .compactMap { Library.photo(at: $0.url) }
        if !back.isEmpty { change(Library.sorted(photos + back), current: back.first) }
    }

    /// Changes the list and shows `current`. Photos that stay keep what is already decoded.
    private func change(_ next: [Photo], current: Photo?) {
        photos = next
        recount()
        loader?.photos = next
        readStars()
        regroup()
        index = current.flatMap { photo in next.firstIndex { $0.url == photo.url } } ?? 0
        side = min(side, max(1, next.count))
        slide()
        DispatchQueue.main.async { self.strip.update(self.photos, stacks: self.stacks, current: self.index) }
        guard !next.isEmpty else {
            area.panes.forEach { $0.show(nil); $0.label(nil, isCurrent: false) }
            nameLabel.stringValue = ""
            stateLabel.stringValue = ""
            return say("No photos left here. ⌘Z brings the last ones back.")
        }
        go(to: index, askedAt: ProcessInfo.processInfo.systemUptime)
    }

    /// Shows a short message for a few seconds.
    private func tell(_ text: String) {
        noticeCount += 1
        let count = noticeCount
        notice = text
        updateState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard count == self.noticeCount else { return }
            self.notice = nil
            self.updateState()
        }
    }

    // MARK: Window and menu

    private func say(_ text: String?) { message.stringValue = text ?? ""; message.isHidden = text == nil }

    private func alert(_ text: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "InstaRaw"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.08, alpha: 1)
        window.contentMinSize = NSSize(width: 820, height: 480)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("viewer")
        for (number, pane) in area.panes.enumerated() {
            pane.onKey = { [weak self] in self?.key($0) ?? false }
            pane.onDrop = { [weak self] in self?.open($0) }
            // All photos zoom and pan together, also those not on screen yet.
            pane.onPan = { [weak self, unowned pane] in self?.area.panes.forEach { $0.viewport = pane.viewport } }
            pane.onZoom = { [weak self, unowned pane] in
                pane.onPan()
                guard let self, self.loader != nil else { return }
                self.display()
            }
            pane.onPress = { [weak self] in
                guard let self, self.side > 1, self.visible.contains(self.start + number), self.start + number != self.index else { return false }
                self.go(to: self.start + number, askedAt: ProcessInfo.processInfo.systemUptime)
                return true
            }
        }
        strip.onSelect = { [weak self] in self?.go(to: $0, askedAt: ProcessInfo.processInfo.systemUptime) }
        folders.onOpen = { [weak self] url in
            guard let self, self.keySheet == nil else { return }
            self.openCount += 1
            if !self.photos.isEmpty, self.withSubfolders, let opened = self.folders.opened, same(opened, url) { self.reread(url) } else { self.open(folder: url, recursive: true) }
        }
        // The next card can have files with the same names, and a delete must never reach those.
        folders.onRemoved = { [weak self] disk in
            guard let self, self.photos.contains(where: { $0.url.path.hasPrefix(disk.path + "/") }) else { return }
            self.closePhotos("\(disk.lastPathComponent) was removed.")
        }
        tools.onCommand = { [weak self] in self?.run($0, byKey: false) }
        tools.onRate = { [weak self] in
            self?.rate($0)
            self?.hint("stars", "\($0)")
        }
        message.alignment = .center
        message.font = .systemFont(ofSize: 15)
        message.textColor = .secondaryLabelColor
        stateLabel.alignment = .right
        let content = window.contentView!
        for view in [folders, tools, area, message, nameLabel, stateLabel, strip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        foldersWidth = folders.widthAnchor.constraint(equalToConstant: 0)
        toolsWidth = tools.widthAnchor.constraint(equalToConstant: 0)
        stripBottom = strip.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        addBarButtons()
        placeBars()
        NSLayoutConstraint.activate([
            foldersWidth, toolsWidth,
            folders.topAnchor.constraint(equalTo: content.topAnchor),
            folders.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            folders.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            tools.topAnchor.constraint(equalTo: content.topAnchor),
            tools.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tools.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            area.topAnchor.constraint(equalTo: content.topAnchor),
            area.leadingAnchor.constraint(equalTo: folders.trailingAnchor),
            area.trailingAnchor.constraint(equalTo: tools.leadingAnchor),
            area.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -8),
            message.centerXAnchor.constraint(equalTo: area.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: area.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: area.widthAnchor, constant: -40),
            nameLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            nameLabel.bottomAnchor.constraint(equalTo: strip.topAnchor, constant: -6),
            stateLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stateLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            stateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 12),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stripBottom,
            strip.heightAnchor.constraint(equalToConstant: Strip.height),
        ])
    }

    @objc private func becomeDefault() {
        if DefaultApp.mustMoveFirst {
            let first = NSAlert()
            first.messageText = "Move InstaRaw to Applications first"
            first.informativeText = "Then open it from there and choose this again."
            first.runModal()
            return
        }
        let types = DefaultApp.offered(for: photos.map(\.url))
        guard !types.isEmpty else { return }
        changeDefault(types, question: "Open photos with InstaRaw?",
                      detail: "macOS will ask you once for each type: \(types.map(DefaultApp.name).joined(separator: ", ")). Choose Use “InstaRaw” each time.\n\nTo add another type, open a folder that has it and choose this again.",
                      button: "Continue", done: "Photos now open in InstaRaw", work: DefaultApp.take)
    }

    @objc private func stopBeingDefault() {
        let types = DefaultApp.taken
        guard !types.isEmpty else { return }
        changeDefault(types, question: "Stop opening photos with InstaRaw?",
                      detail: "macOS will ask you once for each type: \(types.map(DefaultApp.name).joined(separator: ", ")). Each goes back to the app that opened it before.",
                      button: "Continue", done: "Photos open in their earlier apps again") { _ in await DefaultApp.giveBack() }
    }

    private func changeDefault(_ types: [UTType], question: String, detail: String, button: String, done: String, work: @escaping ([UTType]) async -> [UTType]) {
        let ask = NSAlert()
        ask.messageText = question
        ask.informativeText = detail
        ask.addButton(withTitle: button)
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        changingDefault = true
        Task { @MainActor in
            let left = await work(types)
            changingDefault = false
            log.notice("default app: \(types.count - left.count) of \(types.count) types changed")
            let result = NSAlert()
            result.messageText = left.isEmpty ? done : "Not changed: \(left.map(DefaultApp.name).joined(separator: ", "))"
            result.runModal()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if NSApp.modalWindow != nil { return false }
        if let command = (item.representedObject as? String).flatMap(Command.init) {
            item.state = isOn(command) ? .on : .off
            return can(command)
        }
        switch item.action {
        case #selector(becomeDefault): return !changingDefault && !DefaultApp.offered(for: photos.map(\.url)).isEmpty
        case #selector(stopBeingDefault): return !changingDefault && !DefaultApp.taken.isEmpty
        case #selector(menuRate): return keySheet == nil && current.map(Sidecar.canRate) ?? false
        default: return true
        }
    }

    @objc private func menuRate(_ item: NSMenuItem) {
        rate(item.tag)
        hint("stars", "\(item.tag)")
    }

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            bar.addItem(holder)
        }
        let full = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        menu("InstaRaw", [
            NSMenuItem(title: "About InstaRaw", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            NSMenuItem.separator(),
            NSMenuItem(title: "Open Photos with InstaRaw by Default…", action: #selector(becomeDefault), keyEquivalent: ""),
            NSMenuItem(title: "Stop Opening Photos by Default…", action: #selector(stopBeingDefault), keyEquivalent: ""),
            NSMenuItem.separator(),
            NSMenuItem(title: "Quit InstaRaw", action: #selector(NSApplication.terminate), keyEquivalent: "q"),
        ])
        /// `equivalent` is for ⌘ keys. Single keys are named in the title.
        func item(_ command: Command, _ equivalent: String = "") -> NSMenuItem {
            let title = equivalent.isEmpty && !command.key.isEmpty ? "\(command.title) (\(command.key))" : command.title
            let item = NSMenuItem(title: title, action: #selector(menuCommand), keyEquivalent: equivalent)
            item.representedObject = command.rawValue
            return item
        }
        menu("File", [
            item(.open, "o"), item(.copyKeepers, "e"), item(.trashRejects, "\u{8}"),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w"),
        ])
        menu("Edit", [item(.undo, "z")])
        // Single keys are handled by the photo, so the menu bar does not flash on every press.
        menu("Photo", [item(.keep), item(.reject), item(.clear), item(.trash), .separator(), item(.zoom)])
        menu("Stars", (0...5).reversed().map { count in
            let item = NSMenuItem(title: count == 0 ? "No Stars (0)" : "\(String(repeating: "★", count: count)) (\(count))", action: #selector(menuRate), keyEquivalent: "")
            item.tag = count
            return item
        })
        menu("View", [
            item(.folders), item(.strip), item(.tools), item(.bars), .separator(),
            item(.bursts), item(.compare), item(.alone), .separator(),
            item(.focus), item(.exposure), .separator(), full,
        ])
        menu("Help", [item(.keys), item(.tour)])
        NSApp.helpMenu = bar.items.last?.submenu
        NSApp.mainMenu = bar
    }
}

/// Finder and a folder scan can spell the same path differently.
private func same(_ a: URL, _ b: URL) -> Bool { a == b || a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
