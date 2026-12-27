import Foundation

public enum Quality: Int { case preview, screen, full }

/// Keeps the photos around the current one decoded, so the next key press only has to show memory.
/// Use from the main thread. Decoding runs on background queues.
public final class Loader {
    public var onLoad: (URL) -> Void = { _ in }
    private var errors: [URL: Error] = [:]
    public var screenPixels: CGFloat = 3456

    private struct Slot: Hashable { let url: URL; let quality: Quality }
    /// Photos can leave and come back. What is already decoded for the others stays. Call `focus` after a change.
    public var photos: [Photo] {
        didSet {
            focusCount += 1
            let present = Set(photos.map(\.url))
            for (slot, operation) in running where !present.contains(slot.url) {
                operation.cancel()
                running[slot] = nil
            }
            errors = errors.filter { present.contains($0.key) }
            noPreview.formIntersection(present)
        }
    }
    private var pictures: [Slot: DecodedPhoto] = [:]
    private var running: [Slot: Operation] = [:]
    private var noPreview: Set<URL> = []
    private var focusCount = 0
    private let previewQueue = OperationQueue()
    private let rawQueue = OperationQueue()

    public init(photos: [Photo]) {
        self.photos = photos
        previewQueue.maxConcurrentOperationCount = 4
        previewQueue.qualityOfService = .userInteractive
        rawQueue.maxConcurrentOperationCount = 2
        rawQueue.qualityOfService = .userInitiated
    }

    public func error(_ index: Int) -> Error? { errors[photos[index].url] }

    /// The best picture in memory for a photo drawn at `scale`, where 1 is 100% and nil fits the window.
    /// The screen copy looks better than `full` until the photo is drawn with more pixels than the copy has.
    public func best(_ index: Int, scale: CGFloat? = nil) -> (picture: DecodedPhoto, quality: Quality)? {
        let url = photos[index].url
        let screen = pictures[Slot(url: url, quality: .screen)]
        let needsFull = scale.map { $0 * max(screen?.fullSize.width ?? 0, screen?.fullSize.height ?? 0) > (screen?.pixels ?? 0) } ?? false
        for quality in needsFull ? [Quality.full, .preview] : [.screen, .preview] {
            if let picture = pictures[Slot(url: url, quality: quality)] { return (picture, quality) }
        }
        return nil
    }

    /// Prepares the photos around `index`. `full` lists the photos to render completely, when they are not simply the nearest ones.
    public func focus(_ index: Int, step: Int, full: [Int]? = nil) {
        guard photos.indices.contains(index) else { return }
        focusCount += 1
        let count = focusCount
        func slots(_ offsets: [Int], _ quality: Quality) -> [Slot] {
            offsets.map { index + $0 }.filter(photos.indices.contains).map { Slot(url: photos[$0].url, quality: quality) }
        }
        let url = photos[index].url
        let rendered = [0] + (full?.map { $0 - index }.filter { $0 != 0 } ?? [step, 2 * step, -step])
        let near = [0] + (1...12).map { $0 * step } + (1...8).map { -$0 * step }
        let previews = slots(near + rendered.filter { !near.contains($0) }, .preview)
        // One render gives both RAW sizes. It runs under the `full` slot.
        let raws = slots(rendered, .full)
        let wanted = previews + raws
        let keep = Set(wanted + raws.map { Slot(url: $0.url, quality: .screen) })

        for (slot, operation) in running where !keep.contains(slot) {
            operation.cancel()
            running[slot] = nil
        }
        // The photo on screen goes ahead of any neighbour that was queued earlier.
        for (slot, operation) in running {
            operation.queuePriority = slot.url == url ? .veryHigh : .normal
            if slot.url == url { operation.dependencies.forEach(operation.removeDependency) }
        }
        for slot in wanted where slot.quality == .preview { load(slot, on: previewQueue) }
        // Freeing hundreds of megabytes takes a while, so it never happens on the main thread.
        let old = pictures.filter { !keep.contains($0.key) }
        pictures = pictures.filter { keep.contains($0.key) }
        DispatchQueue.global(qos: .utility).async { withExtendedLifetime(old) {} }
        // While an arrow key is held down, skip the heavy RAW work and give the disk to the previews.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.focusCount == count else { return }
            let current = Slot(url: url, quality: .full)
            for slot in wanted where slot.quality != .preview { self.load(slot, on: self.rawQueue, after: slot == current ? nil : self.running[current]) }
        }
    }

    public func stop() {
        focusCount += 1
        previewQueue.cancelAllOperations()
        rawQueue.cancelAllOperations()
        onLoad = { _ in }
    }

    private func load(_ slot: Slot, on queue: OperationQueue, after first: Operation? = nil) {
        guard pictures[slot] == nil, running[slot] == nil else { return }
        if slot.quality == .preview ? noPreview.contains(slot.url) : errors[slot.url] != nil { return }
        let url = slot.url, pixels = screenPixels
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let result: Result<[Quality: DecodedPhoto], Error> = autoreleasepool {
                guard slot.quality != .preview else { return .success(Decoder.preview(url, maxPixels: 1616).map { [.preview: $0] } ?? [:]) }
                return Result { try Decoder.full(url, screenPixels: pixels) }.map { [.full: $0.full, .screen: $0.screen] }
            }
            DispatchQueue.main.async {
                guard let self, self.running[slot] === operation else { return }
                self.running[slot] = nil
                switch result {
                case .success(let decoded):
                    if decoded.isEmpty { self.noPreview.insert(url) }
                    for (quality, picture) in decoded { self.pictures[Slot(url: url, quality: quality)] = picture }
                case .failure(let error): self.errors[url] = error
                }
                self.onLoad(url)
                if self.running.isEmpty { DispatchQueue.global(qos: .utility).async { Decoder.freeMemory() } }
            }
        }
        if let first { operation.addDependency(first) }
        running[slot] = operation
        queue.addOperation(operation)
    }
}
