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
            VStack(alignment: .leading, spacing: 6) {
                Text("Without asking, agents here do").font(.callout).foregroundStyle(.secondary)
                Picker("Agents here", selection: $level) {
                    Text(inheritedLabel).tag(TrustLevel?.none)
                    Divider()
                    ForEach(TrustLevel.allCases, id: \.self) { level in
                        Text(Self.describe(level)).tag(TrustLevel?.some(level))
                    }
                }
                .labelsHidden()
                Text(Self.explain(level ?? policy?.level ?? .normal))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Rules in plain words").font(.callout).foregroundStyle(.secondary)
                TextField("Rules", text: $notes, prompt: Text("e.g. never push to main"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(2...6)
                ForEach(inheritedNotes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let files = policy?.instructionFiles, !files.isEmpty {
                    Label("Also reads " + files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "),
                          systemImage: "doc.text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(files.joined(separator: "\n"))
                }
            }
            if let failure {
                Text(failure).font(.callout).foregroundStyle(.orange)
            }
            if isChanged {
                HStack {
                    Spacer()
                    Button("Save Rules", action: save).buttonStyle(.borderedProminent)
                }
            }
        } header: {
            Text("Rules for this folder")
        } footer: {
            Text("For \((folder as NSString).lastPathComponent) and everything below it.")
                .help(folder)
        }
        .task(id: folder) { await load() }
    }

    static func describe(_ level: TrustLevel) -> String {
        switch level {
        case .free: "Anything"
        case .normal: "Routine work"
        case .careful: "Read and edit only"
        }
    }

    static func explain(_ level: TrustLevel) -> String {
        switch level {
        case .free: "Nothing is asked here."
        case .normal: "Asks before what is irreversible or leaves the folder."
        case .careful: "Asks before any command beyond reading and editing."
        }
    }

    /// The choice that keeps the folders above in charge, naming what that means right now.
    private var inheritedLabel: String {
        guard saved?.level == nil, let level = policy?.level else { return "As above" }
        return "As above (\(Self.describe(level)))"
    }

    /// Notes that come from folders above this one.
    private var inheritedNotes: [String] {
        (policy?.notes ?? []).filter { !$0.hasPrefix("In \(FolderPolicy.normalize(folder)):") }
    }

    private var isChanged: Bool {
        level != saved?.level || notes != (saved?.notes ?? "")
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
