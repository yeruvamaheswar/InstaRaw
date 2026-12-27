import Foundation

public enum Copier {
    public struct Result { public var copied = 0, alreadyThere = 0; public var failed: [(name: String, error: Error)] = [] }

    /// Copies photos into `folder`, with the .xmp file that holds a RAW file's stars and edits. An existing file is never replaced: the same photo is skipped, a different one gets a "-1" name.
    public static func copy(_ photos: [Photo], to folder: URL, progress: (Int) -> Void = { _ in }) -> Result {
        let fm = FileManager.default
        var result = Result()
        for (index, photo) in photos.enumerated() {
            progress(index + 1)
            do {
                let (target, isThere) = place(for: photo.url, in: folder)
                if isThere { result.alreadyThere += 1 } else {
                    // Copy under a hidden name first, so a pulled card never leaves half a photo under the real name.
                    let partial = folder.appendingPathComponent(".\(UUID().uuidString).partial")
                    do {
                        try fm.copyItem(at: photo.url, to: partial)
                        try fm.moveItem(at: partial, to: target) // fails if the target exists
                    } catch {
                        try? fm.removeItem(at: partial)
                        throw error
                    }
                    result.copied += 1
                }
                do { try Sidecar.copy(from: photo.url, to: target) } catch { result.failed.append((Sidecar.url(for: photo.url).lastPathComponent, error)) }
            } catch {
                result.failed.append((photo.name, error))
            }
        }
        return result
    }

    /// A free name for the photo, or its name there when the same photo is already in the folder.
    private static func place(for source: URL, in folder: URL) -> (target: URL, isThere: Bool) {
        let fm = FileManager.default
        let stem = source.deletingPathExtension().lastPathComponent
        var target = folder.appendingPathComponent(source.lastPathComponent)
        var number = 0
        // An .xmp file left there by another photo would give this RAW file the wrong stars and edits.
        while fm.fileExists(atPath: target.path) || (Library.isRAW(source) && fm.fileExists(atPath: Sidecar.url(for: target).path)) {
            if fm.contentsEqual(atPath: source.path, andPath: target.path) { return (target, true) }
            number += 1
            target = folder.appendingPathComponent("\(stem)-\(number).\(source.pathExtension)")
        }
        return (target, false)
    }
}
