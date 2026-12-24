import Foundation

public enum Mark: String, Codable { case keep, reject }

/// Keep and reject marks, saved in one JSON file outside the photo folders.
public final class Marks {
    private let file: URL
    private var marks: [String: Mark]

    public init(file: URL) throws {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            marks = try JSONDecoder().decode([String: Mark].self, from: Data(contentsOf: file))
        } else {
            marks = [:]
        }
    }

    public subscript(photo: Photo) -> Mark? { marks[photo.key] }

    /// The mark changes only if it was saved.
    public func set(_ mark: Mark?, for photo: Photo) throws {
        var next = marks
        next[photo.key] = mark
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        marks = next
    }
}
