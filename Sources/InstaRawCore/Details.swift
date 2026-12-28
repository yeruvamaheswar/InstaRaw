import Foundation
import ImageIO

/// What the camera wrote about a photo, as short lines to show.
public enum Details {
    public static func lines(for photo: Photo) -> [String] {
        guard let source = CGImageSourceCreateWithURL(photo.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any] else { return [] }
        let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:], tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func number(_ key: CFString) -> Double? { (exif[key] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        var exposure: [String] = []
        if let time = number(kCGImagePropertyExifExposureTime) { exposure.append(shutter(time)) }
        if let stop = number(kCGImagePropertyExifFNumber) { exposure.append("f/\(short(stop))") }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { exposure.append("ISO \(iso)") }
        if let length = number(kCGImagePropertyExifFocalLength) { exposure.append("\(short(length)) mm") }
        var size: [String] = []
        if let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int {
            let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            size.append(turned ? "\(height) × \(width)" : "\(width) × \(height)")
        }
        if let bytes = try? photo.url.resourceValues(forKeys: [.fileSizeKey]).fileSize { size.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
        return [exposure.joined(separator: "  "), tiff[kCGImagePropertyTIFFModel] as? String, exif[kCGImagePropertyExifLensModel] as? String,
                Bursts.time(in: exif).map { shown.string(from: Date(timeIntervalSince1970: $0)) }, size.joined(separator: "  ")]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func shutter(_ seconds: Double) -> String { seconds < 0.3 ? "1/\(Int(min(1 / seconds, 1_000_000).rounded())) s" : "\(short(seconds)) s" }

    private static func short(_ value: Double) -> String { String(format: "%g", (value * 10).rounded() / 10) }

    /// The camera's own clock, whatever time zone this Mac is in.
    private static let shown: DateFormatter = {
        let format = DateFormatter()
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateStyle = .medium
        format.timeStyle = .medium
        return format
    }()
}
