import Foundation

/// Moves photos to the Trash and back. Nothing here erases a file: on a disk without a Trash, the move fails.
public enum Trash {
    public struct Moved { public let photo: Photo; let trashed: URL }
    public typealias Failure = (photo: Photo, error: Error)

    enum Problem: LocalizedError {
        case changed, occupied
        var errorDescription: String? {
            switch self {
            case .changed: return "The file has changed or is gone since the folder was opened."
            case .occupied: return "Another file now has its name. The photo is still in the Trash."
            }
        }
    }

    public static func move(_ photos: [Photo]) -> (moved: [Moved], failed: [Failure]) {
        var moved: [Moved] = [], failed: [Failure] = []
        for photo in photos {
            do {
                // Another card can have a different photo at the same path.
                guard Library.photo(at: photo.url) == photo else { throw Problem.changed }
                var location: NSURL?
                try FileManager.default.trashItem(at: photo.url, resultingItemURL: &location)
                if let location { moved.append(Moved(photo: photo, trashed: location as URL)) }
            } catch { failed.append((photo, error)) }
        }
        return (moved, failed)
    }

    /// Puts photos back where they were. An existing file is never replaced.
    public static func restore(_ items: [Moved]) -> (restored: [Photo], failed: [(item: Moved, error: Error)]) {
        var restored: [Photo] = [], failed: [(item: Moved, error: Error)] = []
        for item in items {
            do {
                guard !FileManager.default.fileExists(atPath: item.photo.url.path) else { throw Problem.occupied }
                try FileManager.default.moveItem(at: item.trashed, to: item.photo.url)
                restored.append(item.photo)
            } catch { failed.append((item, error)) }
        }
        return (restored, failed)
    }
}
