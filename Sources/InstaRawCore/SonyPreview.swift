import CoreGraphics
import Foundation

/// Finds the JPEG inside a Sony ARW file by reading the file header itself.
/// Apple's RAW reader opens the whole photo first, which takes four times longer than decoding this JPEG.
struct SonyPreview {
    let jpeg: Data
    /// 1, 3, 6 or 8: how the camera was held.
    let orientation: Int
    /// Size of the full photo in pixels, before rotation.
    let width: Int, height: Int

    /// nil for any file that does not look exactly as expected. The caller then uses Apple's reader.
    init?(_ url: URL) {
        guard url.pathExtension.lowercased() == "arw", let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 65536), header.starts(with: [0x49, 0x49, 42, 0]),
              let first = Self.number(header, at: 4, bytes: 4), let main = Self.tags(header, at: first),
              let offset = main[0x201], let length = main[0x202], offset > 0, length > 4, length < 32_000_000,
              let exifOffset = main[0x8769], let exif = Self.tags(header, at: exifOffset),
              let width = exif[0xA002], let height = exif[0xA003], width > 0, height > 0 else { return nil }
        let orientation = main[0x112] ?? 1
        guard [1, 3, 6, 8].contains(orientation) else { return nil }
        guard (try? file.seek(toOffset: UInt64(offset))) != nil, let jpeg = try? file.read(upToCount: length),
              jpeg.count == length, jpeg.starts(with: [0xFF, 0xD8]) else { return nil }
        self.jpeg = jpeg
        self.orientation = orientation
        self.width = width
        self.height = height
    }

    /// The number values of one TIFF directory, by tag.
    private static func tags(_ data: Data, at offset: Int) -> [Int: Int]? {
        guard let count = number(data, at: offset, bytes: 2) else { return nil }
        var tags: [Int: Int] = [:]
        for entry in 0..<count {
            let start = offset + 2 + entry * 12
            guard let tag = number(data, at: start, bytes: 2), let type = number(data, at: start + 2, bytes: 2) else { return nil }
            // 3 is a 2-byte number and 4 is a 4-byte number. No other type is needed here.
            if type == 3 || type == 4, let value = number(data, at: start + 8, bytes: type == 3 ? 2 : 4) { tags[tag] = value }
        }
        return tags
    }

    private static func number(_ data: Data, at offset: Int, bytes: Int) -> Int? {
        guard offset >= 0, offset + bytes <= data.count else { return nil }
        return (0..<bytes).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) }
    }
}
