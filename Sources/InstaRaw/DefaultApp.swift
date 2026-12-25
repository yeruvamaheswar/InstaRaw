import AppKit
import UniformTypeIdentifiers

/// Makes InstaRaw the app that opens photos from Finder, and gives them back to the earlier apps.
/// macOS asks the user to approve every single type, so only the types this user needs are offered.
enum DefaultApp {
    private static let saved = "appsBeforeInstaRaw"
    /// For each type, the earlier app's path and its identifier, which finds the app if it was moved.
    private static var before: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: saved) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: saved) }
    }

    private static func app(for type: UTType) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: type) }
    private static func isOurs(_ type: UTType) -> Bool { app(for: type).flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier }

    /// The everyday types and those in the open folder, without the ones InstaRaw already opens.
    /// GIF is left out because InstaRaw does not play animations, and Photoshop files because people open them to edit.
    static func offered(for photos: [URL]) -> [UTType] {
        let endings = Set(photos.map { $0.pathExtension.lowercased() }).sorted()
        var types: [UTType] = [.jpeg, .png, .heic]
        for type in endings.compactMap({ UTType(filenameExtension: $0) }) where type != .gif && type.identifier != "com.adobe.photoshop-image" && !types.contains(type) { types.append(type) }
        return types.filter { !isOurs($0) }
    }

    /// Types this app took over and still opens.
    static var taken: [UTType] { before.keys.sorted().compactMap { UTType($0) }.filter(isOurs) }

    static func name(_ type: UTType) -> String { (type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? type.identifier).uppercased() }

    /// macOS runs a downloaded app from a temporary place until it is moved. A default set there would soon stop working.
    static var mustMoveFirst: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

    /// Returns the types that InstaRaw does not open afterwards, for example because the user kept the other app.
    static func take(_ types: [UTType]) async -> [UTType] {
        for type in types {
            let old = app(for: type).map { [$0.path, Bundle(url: $0)?.bundleIdentifier ?? ""] }
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
            if isOurs(type) { before[type.identifier] = old ?? [] }
        }
        return types.filter { !isOurs($0) }
    }

    /// Returns the types that InstaRaw still opens afterwards.
    static func giveBack() async -> [UTType] {
        let types = taken
        for type in types {
            let old = before[type.identifier] ?? []
            let here = old.first.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
            let app = here ?? old.last.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } ?? URL(fileURLWithPath: "/System/Applications/Preview.app")
            try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
            if !isOurs(type) { before[type.identifier] = nil }
        }
        return types.filter(isOurs)
    }
}
