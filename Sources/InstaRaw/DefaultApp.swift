import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Makes InstaRaw the app that opens photos from Finder, and gives them back to the earlier apps.
enum DefaultApp {
    private static let saved = "appsBeforeInstaRaw"

    /// GIF is left out because InstaRaw does not play animations, and Photoshop files because people open them to edit.
    private static let types: [UTType] = {
        let common = ["public.jpeg", "public.png", "public.heic", "public.heif", "public.heics", "public.avci", "public.avif", "public.tiff",
                      "org.webmproject.webp", "public.jpeg-xl", "public.jpeg-2000", "public.mpo-image", "com.microsoft.bmp"]
        let raw = (CGImageSourceCopyTypeIdentifiers() as? [String] ?? []).filter { UTType($0)?.conforms(to: .rawImage) == true }
        return (common + raw).compactMap { UTType($0) }
    }()

    private static func isOurs(_ type: UTType) -> Bool {
        NSWorkspace.shared.urlForApplication(toOpen: type).flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    }

    static var isOn: Bool { isOurs(.jpeg) }

    /// macOS runs a downloaded app from a temporary place until it is moved. A default set there would soon stop working.
    static var mustMoveFirst: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// Returns the types that could not be changed.
    static func turnOn() async -> [String] {
        var before = UserDefaults.standard.dictionary(forKey: saved) as? [String: String] ?? [:]
        var failed: [String] = []
        for type in types where !isOurs(type) {
            let old = NSWorkspace.shared.urlForApplication(toOpen: type)?.path
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
                before[type.identifier] = old
                UserDefaults.standard.set(before, forKey: saved)
            } catch { failed.append(type.preferredFilenameExtension ?? type.identifier) }
        }
        return failed
    }

    static func turnOff() async -> [String] {
        let before = UserDefaults.standard.dictionary(forKey: saved) as? [String: String] ?? [:]
        var left = before, failed: [String] = []
        for type in types where isOurs(type) {
            let old = before[type.identifier].map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            let app = old ?? URL(fileURLWithPath: "/System/Applications/Preview.app")
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
                left[type.identifier] = nil
                UserDefaults.standard.set(left, forKey: saved)
            } catch { failed.append(type.preferredFilenameExtension ?? type.identifier) }
        }
        return failed
    }
}
