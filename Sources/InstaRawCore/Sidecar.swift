import Foundation

/// Star ratings, kept where Lightroom and other editors look for them: an .xmp file beside the RAW file.
/// The rest of an .xmp file, such as Lightroom edits, is left exactly as it was.
public enum Sidecar {
    enum Problem: LocalizedError {
        case changed, unreadable(String), busy(String), different
        var errorDescription: String? {
            switch self {
            case .changed: return "The photo has changed or is gone since the folder was opened."
            case .unreadable(let name): return "\(name) is not a file InstaRaw can safely change, so it was left alone."
            case .busy(let name): return "Another app just changed \(name). Try again."
            case .different: return "A different .xmp file is already there and was not replaced, so its stars may differ."
            }
        }
    }

    private static let space = "http://ns.adobe.com/xap/1.0/"

    /// Editors read .xmp files only for camera RAW. DNG, JPEG and the rest keep ratings inside the photo, which InstaRaw never changes.
    public static func canRate(_ photo: Photo) -> Bool { Library.isRAW(photo.url) && photo.url.pathExtension.lowercased() != "dng" }

    static func url(for photo: URL) -> URL { photo.deletingPathExtension().appendingPathExtension("xmp") }

    /// 0 to 5. No file, or no rating in it, is 0.
    public static func stars(for photo: Photo) -> Int {
        guard canRate(photo), let text = try? String(contentsOf: url(for: photo.url), encoding: .utf8), let place = rating(in: text),
              let stars = Double(text[place].trimmingCharacters(in: .whitespacesAndNewlines)), stars.isFinite else { return 0 }
        return Int(min(max(stars, 0), 5))
    }

    public static func set(_ stars: Int, for photo: Photo) throws {
        // Another card can have a different photo at the same path.
        guard Library.photo(at: photo.url) == photo else { throw Problem.changed }
        let file = url(for: photo.url)
        guard FileManager.default.fileExists(atPath: file.path) else {
            guard stars > 0 else { return }
            return try Data(new(stars).utf8).write(to: file, options: .withoutOverwriting)
        }
        let before = try Data(contentsOf: file)
        guard let old = String(data: before, encoding: .utf8), let next = changed(old, to: stars) else { throw Problem.unreadable(file.lastPathComponent) }
        guard next != old else { return }
        // Another app may have saved its edits in the meantime.
        guard try Data(contentsOf: file) == before else { throw Problem.busy(file.lastPathComponent) }
        try Data(next.utf8).write(to: file, options: .atomic)
    }

    /// Takes the .xmp file along when a photo is copied. An existing file is never replaced.
    static func copy(from photo: URL, to target: URL) throws {
        let fm = FileManager.default, source = url(for: photo), copy = url(for: target)
        guard Library.isRAW(photo), fm.fileExists(atPath: source.path) else { return }
        if fm.fileExists(atPath: copy.path) {
            guard fm.contentsEqual(atPath: source.path, andPath: copy.path) else { throw Problem.different }
        } else { try fm.copyItem(at: source, to: copy) }
    }

    private static func new(_ stars: Int) -> String {
        """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="\(space)"
           xmp:Rating="\(stars)"/>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }

    /// The text with only its rating changed, or nil when that is not safe.
    static func changed(_ text: String, to stars: Int) -> String? {
        // Raw text blocks and comments can hold anything, even what looks like a rating. Editors do not write them.
        guard isXML(text), !text.contains("<![CDATA["), !text.contains("<!--") else { return nil }
        var next = text
        if let place = rating(in: text) {
            next.replaceSubrange(place, with: String(stars))
        } else {
            guard stars > 0 else { return text }
            // Another name for Adobe's namespace is legal but never seen. Leave such a file alone.
            guard let tag = match(description, in: text)?.first else { return nil }
            let known = text[tag].contains(#"xmlns:xmp="\#(space)""#)
            next.insert(contentsOf: (known ? "" : #" xmlns:xmp="\#(space)""#) + #" xmp:Rating="\#(stars)""#, at: text.index(tag.lowerBound, offsetBy: "<rdf:Description".count))
        }
        return isXML(next) ? next : nil
    }

    /// The start of a description with all attributes before the rating, read one by one, so text in a caption never looks like a rating.
    private static let description = #"<rdf:Description(?:\s+(?!xmp:Rating\s*=)[\w:.-]+\s*=\s*(?:"[^"]*"|'[^']*'))*+"#

    /// Where the rating's value is. It can be written as an attribute or as an element.
    private static func rating(in text: String) -> Range<String.Index>? {
        for pattern in [description + #"\s+xmp:Rating\s*=\s*"([^"]*)""#, description + #"\s+xmp:Rating\s*=\s*'([^']*)'"#, "<xmp:Rating>([^<]*)</xmp:Rating>"] {
            if let place = match(pattern, in: text)?.last { return place }
        }
        return nil
    }

    /// The first match and its group.
    private static func match(_ pattern: String, in text: String) -> [Range<String.Index>]? {
        guard let found = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<found.numberOfRanges).compactMap { Range(found.range(at: $0), in: text) }
    }

    private static func isXML(_ text: String) -> Bool {
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldProcessNamespaces = true
        return parser.parse()
    }
}
