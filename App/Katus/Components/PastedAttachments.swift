import AppKit
import KatusCore

/// Pasted and dropped images are kept with Katus's data, so the agent can still open them in a later
/// turn; the system's temporary folder is cleared on its own.
enum PastedAttachments {
    static var folder: URL { Paths.base.appending(path: "attachments", directoryHint: .isDirectory) }

    /// Copied files, or a copied image saved to a file. Nothing when the clipboard holds text too: a
    /// selection copied from a page or a document is pasted as text.
    static func read(_ pasteboard: NSPasteboard) -> [URL] {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty {
            return files
        }
        guard pasteboard.availableType(from: [.string]) == nil, let image = NSImage(pasteboard: pasteboard),
              let url = save(image) else { return [] }
        return [url]
    }

    static func save(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        let url = folder.appending(path: UUID().uuidString + ".png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
