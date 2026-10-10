import KatusCore
import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var naming: ProjectNaming?
    @State private var name = ""
    @State private var deleting: Project?
    /// The job whose working folder is being picked from disk. Kept apart from the panel's flag:
    /// SwiftUI clears that one before it hands over the folder picked.
    @State private var folderJob: String?
    @State private var choosingFolder = false
    /// Projects the user closed; new ones start open.
    @AppStorage("collapsedProjects") private var collapsed = ""
    @AppStorage("showsDeletedJobs") private var showsDeleted = false
    @State private var purging: Job?

    /// What the name field is for.
    enum ProjectNaming {
        /// A new project, with the job to move into it when it came from a job's menu.
        case create(moving: String?)
        case rename(Project)
        case renameJob(Job)

        var title: String {
            switch self {
            case .create: "New Project"
            case .rename: "Rename Project"
            case .renameJob: "Rename Job"
            }
        }

        var action: String {
            if case .create = self { return "Create" }
            return "Rename"
        }
    }

    var body: some View {
        let waiting = model.waitingJobIDs
        let projectIDs = Set(model.projects.map(\.id))
        // Jobs in a project live in its folder; a search looks everywhere.
        let loose = query.isEmpty ? model.jobs.filter { $0.projectID.map { !projectIDs.contains($0) } ?? true } : model.jobs
        let groups = JobGroup.make(from: loose, matching: query)
        // Every job that runs or waits, projects' too: the strip is the one place to find them.
        let waitingJobs = model.jobs.filter { waiting.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
        let runningJobs = model.jobs.filter { $0.status == .running && !waiting.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
        List(selection: $selection) {
            Section {
                Label("New job", systemImage: "square.and.pencil")
                    .tag(SidebarItem.newJob)
                Label("Memory", systemImage: "brain")
                    .badge(model.proposals.count)
                    .tag(SidebarItem.memory)
                Label("Routing log", systemImage: "arrow.triangle.branch")
                    .tag(SidebarItem.routing)
                Label("Schedules", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.schedules)
            }
            if query.isEmpty {
                Section {
                    ForEach(model.projects) { project in
                        ProjectFolder(project: project, jobs: model.jobs(in: project), waiting: waiting,
                                      isExpanded: expansion(of: project), jobMenu: jobMenu,
                                      projectMenu: { projectMenu(project) }) { ids in
                            for id in ids { model.moveLater(job: id, to: project.id) }
                        }
                    }
                    if model.projects.isEmpty {
                        Button("New Project…", systemImage: "folder.badge.plus", action: newProject)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    HStack {
                        Text("Projects")
                        Spacer()
                        Button("New Project", systemImage: "plus", action: newProject)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("New project")
                    }
                }
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.jobs) { job in
                        JobRow(job: job, waiting: waiting.contains(job.id))
                            .tag(SidebarItem.job(job.id))
                            .draggable(job.id)
                            .contextMenu { jobMenu(job) }
                    }
                }
            }
            if query.isEmpty, !model.deletedJobs.isEmpty {
                Section("Recently Deleted", isExpanded: $showsDeleted) {
                    ForEach(model.deletedJobs) { job in
                        DeletedJobRow(job: job)
                            .contextMenu {
                                Button("Restore", systemImage: "arrow.uturn.backward") { model.restore(job: job.id) }
                                Button("Delete Now…", systemImage: "trash", role: .destructive) { purging = job }
                            }
                    }
                }
            }
        }
        .onDeleteCommand {
            if case .job(let id) = selection { model.delete(job: id) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if query.isEmpty, !(waitingJobs.isEmpty && runningJobs.isEmpty) {
                VStack(spacing: 0) {
                    ActiveJobsStrip(waiting: waitingJobs, running: runningJobs, waitingIDs: waiting, selection: $selection)
                    Divider()
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search jobs")
        .overlay {
            if !query.isEmpty && groups.isEmpty {
                ContentUnavailableView.search
            } else if model.jobs.isEmpty && model.projects.isEmpty && model.connection == .online {
                ContentUnavailableView("No jobs yet", systemImage: "tray",
                                       description: Text("Your requests show up here."))
            }
        }
        .toolbar {
            Button("New job", systemImage: "square.and.pencil", action: newJob)
                .help("Start a new job (⌘N)")
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button(naming?.action ?? "Save", action: saveName)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result, let job = folderJob { model.setFolder(job: job, to: url.path) }
            folderJob = nil
        }
        .confirmationDialog("Delete “\(purging?.title ?? "")” now?",
                            isPresented: Binding(get: { purging != nil }, set: { if !$0 { purging = nil } }),
                            presenting: purging) { job in
            Button("Delete Now", role: .destructive) { model.purge(job: job.id) }
        } message: { _ in
            Text("It can't be restored afterwards.")
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { project in
            Button("Delete Project", role: .destructive) { delete(project) }
        } message: { project in
            Text("Its \(model.jobs(in: project).count) jobs stay, outside any project.")
        }
    }

    @ViewBuilder
    private func jobMenu(_ job: Job) -> some View {
        Button("Rename…", systemImage: "pencil") { startNaming(.renameJob(job), name: job.title) }
        Menu("Working Folder") {
            if let folder = job.cwd {
                Text((folder as NSString).abbreviatingWithTildeInPath)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                Divider()
            }
            let recent = model.recentFolders.filter { $0 != job.cwd }.prefix(6)
            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(Array(recent), id: \.self) { path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) { model.setFolder(job: job.id, to: path) }
                    }
                }
            }
            Button("Choose Folder…") {
                folderJob = job.id
                choosingFolder = true
            }
            if job.cwd != nil {
                Button("No Folder") { model.setFolder(job: job.id, to: nil) }
            }
        }
        Menu("Move to Project") {
            ForEach(model.projects) { project in
                Button(project.name) { model.moveLater(job: job.id, to: project.id) }
                    .disabled(job.projectID == project.id)
            }
            if !model.projects.isEmpty { Divider() }
            Button("New Project…") { startNaming(.create(moving: job.id), name: "") }
        }
        if job.projectID != nil {
            Button("Remove from Project") { model.moveLater(job: job.id, to: nil) }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { model.delete(job: job.id) }
            .disabled(job.status == .running)
    }

    @ViewBuilder
    private func projectMenu(_ project: Project) -> some View {
        Button("Rename…", systemImage: "pencil") { startNaming(.rename(project), name: project.name) }
        Button("New Job", systemImage: "square.and.pencil") {
            model.newJobProject = project.id
            selection = .newJob
        }
        Divider()
        Button("Delete Project…", systemImage: "trash", role: .destructive) { deleting = project }
    }

    private func expansion(of project: Project) -> Binding<Bool> {
        Binding {
            !collapsedIDs.contains(project.id)
        } set: { expanded in
            var ids = collapsedIDs
            if expanded { ids.remove(project.id) } else { ids.insert(project.id) }
            collapsed = ids.sorted().joined(separator: ",")
        }
    }

    private var collapsedIDs: Set<String> {
        Set(collapsed.split(separator: ",").map(String.init))
    }

    private func newJob() {
        selection = .newJob
    }

    private func newProject() {
        startNaming(.create(moving: nil), name: "")
    }

    private func startNaming(_ purpose: ProjectNaming, name: String) {
        self.name = name
        naming = purpose
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let purpose = naming else { return }
        Task {
            do {
                switch purpose {
                case .create(let moving):
                    let project = try await model.createProject(named: trimmed)
                    if let moving { try await model.move(job: moving, to: project.id) }
                case .rename(let project):
                    try await model.rename(project, to: trimmed)
                case .renameJob(let job):
                    try await model.rename(job: job.id, to: trimmed)
                }
            } catch {
                model.actionError = "Could not save the name: \(error.localizedDescription)"
            }
        }
    }

    private func delete(_ project: Project) {
        Task {
            do {
                try await model.delete(project)
            } catch {
                model.actionError = "Could not delete the project: \(error.localizedDescription)"
            }
        }
    }
}
