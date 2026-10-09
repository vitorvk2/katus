import SwiftUI
import UniformTypeIdentifiers

/// Where a code job runs: no folder, a recent project, or one picked from disk.
struct FolderPicker: View {
    @Binding var folder: String?
    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        Menu {
            Button("No folder", systemImage: "nosign", action: clear)
            if !model.recentFolders.isEmpty {
                Section("Recent") {
                    ForEach(model.recentFolders.prefix(8), id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) { folder = path }
                            .help(path)
                    }
                }
            }
            Divider()
            Button("Choose folder…", systemImage: "folder.badge.plus", action: choose)
        } label: {
            Label(folder.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "No folder", systemImage: "folder")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(folder ?? "Code jobs run inside this folder")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { folder = url.path }
        }
    }

    private func clear() {
        folder = nil
    }

    private func choose() {
        choosing = true
    }
}
