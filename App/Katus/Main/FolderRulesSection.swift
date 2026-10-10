import KatusCore
import SwiftUI

/// What agents may do in the job's folder without asking. Rules belong to the folder and
/// everything below it, so they change as the user moves between projects.
struct FolderRulesSection: View {
    let folder: String
    @Environment(AppModel.self) private var model
    @State private var level: TrustLevel?
    @State private var notes = ""
    @State private var saved: FolderRule?
    @State private var policy: FolderPolicyInfo?
    @State private var failure: String?

    var body: some View {
        Section {
            Picker("Agents here", selection: $level) {
                Text("Same as the folder above").tag(TrustLevel?.none)
                Text("Work freely").tag(TrustLevel?.some(.free))
                Text("Ask about what matters").tag(TrustLevel?.some(.normal))
                Text("Ask beyond reading and editing").tag(TrustLevel?.some(.careful))
            }
            TextField("Rules in plain words, e.g. never push to main", text: $notes, axis: .vertical)
                .lineLimit(2...6)
            if let policy {
                LabeledContent("In force", value: Self.describe(policy.level))
                ForEach(policy.notes.filter { !$0.hasPrefix("In \(folder):") }, id: \.self) { note in
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
                if !policy.instructionFiles.isEmpty {
                    Text("Also reads " + policy.instructionFiles.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.secondary)
                        .help(policy.instructionFiles.joined(separator: "\n"))
                }
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.orange)
            }
            Button("Save Rules", action: save)
                .disabled(level == saved?.level && notes == (saved?.notes ?? ""))
        } header: {
            Text("Rules for this folder")
        } footer: {
            Text((folder as NSString).abbreviatingWithTildeInPath + " and everything below it.")
        }
        .task(id: folder) { await load() }
    }

    static func describe(_ level: TrustLevel) -> String {
        switch level {
        case .free: "Work freely"
        case .normal: "Ask about what matters"
        case .careful: "Ask beyond reading and editing"
        }
    }

    private func load() async {
        do {
            let path = FolderPolicy.normalize(folder)
            saved = try await model.folderRules().first { $0.path == path }
            level = saved?.level
            notes = saved?.notes ?? ""
            policy = try await model.policy(for: folder)
            failure = nil
        } catch {
            failure = "Could not read the rules: \(error.localizedDescription)"
        }
    }

    private func save() {
        Task {
            do {
                try await model.save(FolderRule(path: folder, level: level, notes: notes))
                await load()
            } catch {
                failure = "Could not save the rules: \(error.localizedDescription)"
            }
        }
    }
}
