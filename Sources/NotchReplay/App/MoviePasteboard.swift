import AppKit
import FlashPillCore

/// Finder Services may use the legacy filename list even when the drag source uses file URLs.
@MainActor
enum MoviePasteboard {
    static func single(_ board: NSPasteboard) -> URL? {
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if let paths = board.propertyList(forType: filenames) as? [String] {
            guard paths.count == 1, let path = paths.first, path.hasPrefix("/") else { return nil }
            return MovieSelection.single([URL(fileURLWithPath: path)])
        }
        guard board.pasteboardItems?.count == 1,
              let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        else { return nil }
        return MovieSelection.single(urls)
    }
}
