import AppKit
import SwiftUI

/// Opens a job's folder in Finder or Terminal; short labels so they fit the inspector.
struct FolderButtons: View {
    let path: String

    var body: some View {
        HStack {
            Button("Finder", systemImage: "folder", action: showInFinder)
                .help("Show \(path) in Finder")
            Button("Terminal", systemImage: "terminal", action: openTerminal)
                .help("Open \(path) in Terminal")
        }
    }

    private func showInFinder() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    private func openTerminal() {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
