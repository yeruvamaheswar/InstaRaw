import Foundation
import UniformTypeIdentifiers

public struct Photo: Equatable {
    public let url: URL
    /// Name, size and date: marks follow a photo from the card to the disk, and two cards never mix.
    public let key: String
    public var name: String { url.lastPathComponent }
}

public enum Library {
    static let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .contentTypeKey]

    public static func isRAW(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false
    }

    /// RAW photos under `folder`, sorted by path. Hidden files are skipped, which includes the "._" files macOS leaves on cards.
    public static func scan(_ folder: URL, recursive: Bool = true) throws -> [Photo] {
        // The enumerator hides an unreadable top folder, so read it once here to surface that error.
        _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: options) else { return [] }
        var photos: [Photo] = []
        for case let url as URL in files where isRAW(url) {
            if let photo = photo(at: url) { photos.append(photo) }
        }
        return sorted(photos)
    }

    /// True when opening `folder` would list this photo.
    public static func contains(_ url: URL, in folder: URL, recursive: Bool) -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().path, root = folder.resolvingSymlinksInPath().path
        return parent == root || (recursive && parent.hasPrefix(root.hasSuffix("/") ? root : root + "/"))
    }

    public static func sorted(_ photos: [Photo]) -> [Photo] {
        photos.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    /// Reads the file's details from disk. nil when there is no file.
    public static func photo(at url: URL) -> Photo? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
        let date = Int(values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        return Photo(url: url, key: "\(url.lastPathComponent)|\(values.fileSize ?? 0)|\(date)")
    }
}
