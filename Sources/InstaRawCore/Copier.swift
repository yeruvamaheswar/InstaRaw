import Foundation

public enum Copier {
    public struct Result { public var copied = 0, alreadyThere = 0; public var failed: [(name: String, error: Error)] = [] }

    /// Copies photos into `folder`. An existing file is never replaced: the same photo is skipped, a different one gets a "-1" name.
    public static func copy(_ photos: [Photo], to folder: URL, progress: (Int) -> Void = { _ in }) -> Result {
        let fm = FileManager.default
        var result = Result()
        for (index, photo) in photos.enumerated() {
            progress(index + 1)
            do {
                guard let target = freeTarget(for: photo.url, in: folder) else { result.alreadyThere += 1; continue }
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
            } catch {
                result.failed.append((photo.name, error))
            }
        }
        return result
    }

    /// nil when the same photo is already in the folder.
    private static func freeTarget(for source: URL, in folder: URL) -> URL? {
        let fm = FileManager.default
        let stem = source.deletingPathExtension().lastPathComponent
        var target = folder.appendingPathComponent(source.lastPathComponent)
        var number = 0
        while fm.fileExists(atPath: target.path) {
            if fm.contentsEqual(atPath: source.path, andPath: target.path) { return nil }
            number += 1
            target = folder.appendingPathComponent("\(stem)-\(number).\(source.pathExtension)")
        }
        return target
    }
}
