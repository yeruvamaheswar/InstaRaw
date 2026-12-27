import AppKit
import InstaRawCore
import os
import UniformTypeIdentifiers

private let log = Logger(subsystem: "io.github.yeruvamaheswar.instaraw", category: "viewer")

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private let photoView = PhotoView()
    private let strip = Strip()
    private let nameLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")

    private var photos: [Photo] = []
    private var index = 0
    private var step = 1
    private var loader: Loader?
    private var marks: Marks?
    /// Stars read from .xmp files. A photo that is missing here has not been read yet.
    private var stars: [URL: Int] = [:]
    private var openCount = 0
    private var copying: String?
    private var quitting = false
    /// The photo on screen. It trails the current photo until the first picture is decoded.
    private var shown: URL?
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
        strip.starsFor = { [weak self] in self?.stars[$0.url] ?? 0 }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if photos.isEmpty && openCount == 0 { say(Self.welcome) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(photoView)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The app stays ready after its window closes, so the next photo opens at once. It keeps no pictures in memory.
    func windowWillClose(_ notification: Notification) {
        openCount += 1
        belongs = { _ in false }
        clear()
        window.title = "InstaRaw"
        say(Self.welcome)
        // Wait for the last decodes to end before their memory is given back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.photos.isEmpty { Decoder.freeMemory() } }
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

    @objc private func openFolder() {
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
            case .failure(let error):
                if self.photos.isEmpty { self.say(Self.welcome) }
                self.alert("\(folder.lastPathComponent) cannot be opened.", error)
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
        index = 0
        shown = nil
        step = 1
        strip.load([])
        photoView.show(nil)
        nameLabel.stringValue = ""
        stateLabel.stringValue = ""
    }

    private func show(_ found: [Photo], title: String) {
        clear()
        window.title = title
        guard !found.isEmpty else { return say("No photos in \(title).") }
        say(nil)
        photos = found
        strip.load(found)
        let loader = Loader(photos: found)
        loader.onLoad = { [weak self] url in if let self, self.current?.url == url { self.display() } }
        self.loader = loader
        readStars()
        go(to: 0, askedAt: ProcessInfo.processInfo.systemUptime)
    }

    // MARK: Move and display

    private var current: Photo? { photos.indices.contains(index) ? photos[index] : nil }

    private func go(to target: Int, askedAt: TimeInterval) {
        guard photos.indices.contains(target), let loader else { return }
        let url = photos[target].url
        if target != index { step = target > index ? 1 : -1 }
        index = target
        self.askedAt = askedAt
        if let screen = window.screen { loader.screenPixels = max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor }
        display()
        // The photo reaches the screen first. Preloading and the thumbnails follow, and are skipped if another move came in.
        DispatchQueue.main.async {
            guard self.loader === loader, self.current?.url == url else { return }
            loader.focus(self.index, step: self.step)
            self.strip.select(self.index)
        }
        // Leave the last photo up for a moment instead of flashing black, but never long enough to mark the wrong one.
        if loader.best(index, scale: photoView.viewport.scale) == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { if self.current?.url == url, self.shown != url { self.photoView.show(nil) } }
        }
    }

    private func display() {
        guard let loader, let photo = current else { return }
        let error = loader.error(index)
        nameLabel.stringValue = "\(photo.name)    \(index + 1) of \(photos.count)"
        if let best = loader.best(index, scale: photoView.viewport.scale) {
            say(nil)
            let asked = askedAt
            askedAt = nil
            shown = photo.url
            photoView.show(best.picture) {
                guard let asked else { return }
                let ms = (ProcessInfo.processInfo.systemUptime - asked) * 1000
                log.notice("shown \(photo.name, privacy: .public) as \(best.quality.rawValue) in \(ms, format: .fixed(precision: 1), privacy: .public) ms")
            }
        } else if let error {
            askedAt = nil
            shown = photo.url
            photoView.show(nil)
            say(error.localizedDescription)
            log.error("cannot read \(photo.name, privacy: .public)")
        }
        photoView.setAccessibilityLabel(photo.name)
        updateState()
    }

    private func updateState() {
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
        switch marks?[photos[index]] {
        case .keep: parts.append("✓ Keep")
        case .reject: parts.append("✕ Reject")
        case nil: break
        }
        if let count = stars[photos[index].url], count > 0 { parts.append(String(repeating: "★", count: count)) }
        stateLabel.stringValue = parts.joined(separator: "    ")
    }

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.specialKey {
        case .rightArrow?, .downArrow?: go(to: index + 1, askedAt: event.timestamp); return true
        case .leftArrow?, .upArrow?: go(to: index - 1, askedAt: event.timestamp); return true
        case .home?: go(to: 0, askedAt: event.timestamp); return true
        case .end?: go(to: photos.count - 1, askedAt: event.timestamp); return true
        default: break
        }
        if event.specialKey == .delete || event.specialKey == .deleteForward {
            // A held key deletes one photo, not a row of them.
            if !event.isARepeat { trashCurrent() }
            return true
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case " ", "z": if !event.isARepeat { photoView.toggleZoom() }
        case "p": mark(.keep)
        case "x": mark(.reject)
        case "u": mark(nil)
        case let digit? where ("0"..."5").contains(digit): rate(Int(digit)!)
        default: return false
        }
        return true
    }

    // MARK: Marks and copy

    private func mark(_ mark: Mark?) {
        // Never mark a photo the user cannot see yet.
        guard let marks, let photo = current, shown == photo.url else { return NSSound.beep() }
        do { try marks.set(mark, for: photo) } catch { alert("The mark was not saved.", error) }
        strip.refresh(index)
        updateState()
    }

    private func rate(_ count: Int) {
        guard let photo = current, shown == photo.url else { return NSSound.beep() }
        guard Sidecar.canRate(photo) else { return tell("Stars work on camera RAW files only") }
        do { try Sidecar.set(count, for: photo); stars[photo.url] = count } catch { alert("The stars were not saved.", error) }
        strip.refresh(index)
        updateState()
    }

    /// Reads the stars of photos new to the list. Stars given in the meantime win.
    private func readStars() {
        let unread = photos.filter { stars[$0.url] == nil }, count = openCount
        guard !unread.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Dictionary(unread.map { ($0.url, Sidecar.stars(for: $0)) }) { first, _ in first }
            DispatchQueue.main.async {
                guard count == self.openCount else { return }
                self.stars.merge(found) { mine, _ in mine }
                self.strip.refreshAll()
                self.updateState()
            }
        }
    }

    private var keepers: [Photo] { photos.filter { marks?[$0] == .keep } }

    @objc private func copyKeepers() {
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

    @objc private func trashCurrent() {
        // Never delete a photo the user cannot see yet.
        guard let photo = current, shown == photo.url else { return NSSound.beep() }
        trash([photo])
    }

    @objc private func trashRejects() {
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

    @objc private func undoTrash() {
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
        loader?.photos = next
        readStars()
        index = current.flatMap { photo in next.firstIndex { $0.url == photo.url } } ?? 0
        DispatchQueue.main.async { self.strip.update(self.photos, current: self.index) }
        guard !next.isEmpty else {
            shown = nil
            photoView.show(nil)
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
        window.contentMinSize = NSSize(width: 600, height: 400)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("viewer")
        photoView.onKey = { [weak self] in self?.key($0) ?? false }
        photoView.onDrop = { [weak self] in self?.open($0) }
        photoView.onZoom = { [weak self] in
            guard let self, self.loader != nil else { return }
            self.display()
        }
        strip.onSelect = { [weak self] in self?.go(to: $0, askedAt: ProcessInfo.processInfo.systemUptime) }
        message.alignment = .center
        message.font = .systemFont(ofSize: 15)
        message.textColor = .secondaryLabelColor
        stateLabel.alignment = .right
        let content = window.contentView!
        for view in [photoView, message, nameLabel, stateLabel, strip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            photoView.topAnchor.constraint(equalTo: content.topAnchor),
            photoView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            photoView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            photoView.bottomAnchor.constraint(equalTo: nameLabel.topAnchor, constant: -8),
            message.centerXAnchor.constraint(equalTo: photoView.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: photoView.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: photoView.widthAnchor, constant: -40),
            nameLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            nameLabel.bottomAnchor.constraint(equalTo: strip.topAnchor, constant: -6),
            stateLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stateLabel.centerYAnchor.constraint(equalTo: nameLabel.centerYAnchor),
            stateLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 12),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            strip.heightAnchor.constraint(equalToConstant: 74),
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
        switch item.action {
        case #selector(becomeDefault): return !changingDefault && !DefaultApp.offered(for: photos.map(\.url)).isEmpty
        case #selector(stopBeingDefault): return !changingDefault && !DefaultApp.taken.isEmpty
        case #selector(copyKeepers): return copying == nil && trashing == 0 && !keepers.isEmpty
        case #selector(trashRejects): return copying == nil && !rejects.isEmpty
        case #selector(trashCurrent): return copying == nil && !photos.isEmpty
        case #selector(undoTrash): return copying == nil && trashing == 0 && !trashed.isEmpty
        case #selector(menuKeep), #selector(menuReject), #selector(menuClear), #selector(menuZoom): return !photos.isEmpty
        case #selector(menuRate): return current.map(Sidecar.canRate) ?? false
        default: return true
        }
    }

    @objc private func menuKeep() { mark(.keep) }
    @objc private func menuReject() { mark(.reject) }
    @objc private func menuClear() { mark(nil) }
    @objc private func menuRate(_ item: NSMenuItem) { rate(item.tag) }
    @objc private func menuZoom() { photoView.toggleZoom() }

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
        let delete = NSMenuItem(title: "Move Rejects to Trash…", action: #selector(trashRejects), keyEquivalent: "\u{8}")
        menu("File", [
            NSMenuItem(title: "Open…", action: #selector(openFolder), keyEquivalent: "o"),
            NSMenuItem(title: "Copy Keepers…", action: #selector(copyKeepers), keyEquivalent: "e"),
            delete,
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w"),
        ])
        menu("Edit", [NSMenuItem(title: "Undo Move to Trash", action: #selector(undoTrash), keyEquivalent: "z")])
        // Single keys are named in the titles and handled by the photo, so the menu bar does not flash on every press.
        menu("Photo", [
            NSMenuItem(title: "Keep (P)", action: #selector(menuKeep), keyEquivalent: ""),
            NSMenuItem(title: "Reject (X)", action: #selector(menuReject), keyEquivalent: ""),
            NSMenuItem(title: "Clear Mark (U)", action: #selector(menuClear), keyEquivalent: ""),
            NSMenuItem(title: "Move to Trash (Delete)", action: #selector(trashCurrent), keyEquivalent: ""),
            NSMenuItem.separator(),
            NSMenuItem(title: "Zoom to 100% (Space)", action: #selector(menuZoom), keyEquivalent: ""),
        ])
        menu("Stars", (0...5).reversed().map { count in
            let item = NSMenuItem(title: count == 0 ? "No Stars (0)" : "\(String(repeating: "★", count: count)) (\(count))", action: #selector(menuRate), keyEquivalent: "")
            item.tag = count
            return item
        })
        menu("View", [full])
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
