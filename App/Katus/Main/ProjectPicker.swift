import KatusCore
import SwiftUI

/// The project a new job goes in.
struct ProjectPicker: View {
    @Binding var project: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        let chosen = model.projects.first { $0.id == project }
        Menu {
            Button("No project", systemImage: "nosign") { project = nil }
            if !model.projects.isEmpty {
                Section("Projects") {
                    ForEach(model.projects) { item in
                        Button(item.name) { project = item.id }
                    }
                }
            }
        } label: {
            Label(chosen?.name ?? "No project", systemImage: chosen == nil ? "folder" : "folder.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("The project this job goes in")
    }
}
