import Foundation
import ImageIO

/// Finds shots taken in quick succession.
public enum Bursts {
    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format
    }()

    /// When the camera took the photo, in seconds by its own clock. nil when the file does not say.
    public static func time(of photo: Photo) -> TimeInterval? {
        guard let source = CGImageSourceCreateWithURL(photo.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
              let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        return time(in: exif)
    }

    static func time(in exif: [CFString: Any]) -> TimeInterval? {
        guard let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String, let date = format.date(from: text) else { return nil }
        let part = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String).flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0
        return date.timeIntervalSince1970 + part
    }

    /// Splits the list into bursts and single photos, in order. In a burst each shot follows the last within a second.
    /// Many cameras store whole seconds only. A RAW file and its JPEG are one shot, not a burst.
    public static func stacks(_ photos: [Photo], times: [String: TimeInterval]) -> [Range<Int>] {
        var stacks: [Range<Int>] = [], first = 0
        func shot(_ index: Int) -> String { photos[index].url.deletingPathExtension().path }
        for index in photos.indices {
            if index + 1 < photos.count, photos[index].url.deletingLastPathComponent() == photos[index + 1].url.deletingLastPathComponent(),
               let one = times[photos[index].key], let two = times[photos[index + 1].key], abs(two - one) <= 1 { continue }
            let run = first..<index + 1
            if Set(run.map(shot)).count > 1 { stacks.append(run) } else { stacks += run.map { $0..<$0 + 1 } }
            first = index + 1
        }
        return stacks
    }
}
