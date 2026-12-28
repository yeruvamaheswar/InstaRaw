import Foundation

/// Everything a button or a single key can do. The menus, the sidebar, the sheet of keys and the hints all read this list, so they always agree.
enum Command: String, CaseIterable {
    case open, copyKeepers, trashRejects, undo
    case keep, reject, clear, trash
    case zoom, compare, alone, focus, exposure, bursts
    case folders, strip, tools, bars, keys, tour

    var title: String {
        switch self {
        case .open: return "Open…"
        case .copyKeepers: return "Copy Keepers…"
        case .trashRejects: return "Trash All Rejects…"
        case .undo: return "Undo Move to Trash"
        case .keep: return "Keep"
        case .reject: return "Reject"
        case .clear: return "Clear Mark"
        case .trash: return "Move to Trash"
        case .zoom: return "Zoom to 100%"
        case .compare: return "Compare Side by Side"
        case .alone: return "Stop Comparing"
        case .focus: return "Show What Is Sharp"
        case .exposure: return "Show Blown Out, Black"
        case .bursts: return "Group Bursts"
        case .folders: return "Folders on the Left"
        case .tools: return "Tools on the Right"
        case .strip: return "Thumbnails Below"
        case .bars: return "Hide or Show All Three"
        case .keys: return "All Shortcuts"
        case .tour: return "Show the Tour"
        }
    }

    /// The shortcut, as shown to people.
    var key: String {
        switch self {
        case .open: return "⌘O"
        case .copyKeepers: return "⌘E"
        case .trashRejects: return "⌘⌫"
        case .undo: return "⌘Z"
        case .keep: return "P"
        case .reject: return "X"
        case .clear: return "U"
        case .trash: return "Delete"
        case .zoom: return "Space"
        case .compare: return "C"
        case .alone: return "Esc"
        case .focus: return "F"
        case .exposure: return "E"
        case .bursts: return "B"
        case .folders: return "L"
        case .tools: return "R"
        case .strip: return "T"
        case .bars: return "Tab"
        case .keys: return "?"
        case .tour: return ""
        }
    }

    /// The command for a key typed without ⌘, ⌃ or ⌥.
    static func typed(_ text: String) -> Command? {
        switch text {
        case " ", "z": return .zoom
        case "\u{1b}": return .alone
        case "\t": return .bars
        case "\u{7f}", "\u{8}": return .trash
        case "?", "/": return .keys
        default: return allCases.first { $0.key.count == 1 && $0.key.lowercased() == text }
        }
    }

    /// The sheet of keys: columns of groups.
    static let sheet: [[(title: String, rows: [(key: String, title: String)])]] = {
        func rows(_ commands: Command...) -> [(key: String, title: String)] { commands.map { ($0.key, $0.title) } }
        return [
            [("Move", [("← →", "Previous, Next"), ("↑ ↓", "The Same, Also Inside a Burst"), ("Home End", "First, Last")]),
             ("Decide", rows(.keep, .reject, .clear) + [("1 – 5", "Stars, RAW Files Only"), ("0", "No Stars")] + rows(.trash, .undo))],
            [("Look Closer", [("Pinch", "Zoom In and Out"), ("Drag", "Move Around, or Scroll")] + [("Space, Z", Command.zoom.title)] + rows(.focus, .exposure)),
             ("Similar Shots", rows(.compare, .alone, .bursts))],
            [("Whole Shoot", rows(.open, .copyKeepers, .trashRejects)),
             ("Window", rows(.folders, .strip, .tools, .bars, .keys) + [("⌃⌘F", "Full Screen")])],
        ]
    }()
}
