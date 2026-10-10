import KatusCore
import SwiftUI

/// Projects: folders the user keeps jobs in.
extension AppModel {
    func jobs(in project: Project) -> [Job] {
        jobs.filter { $0.projectID == project.id }
    }

    @discardableResult
    func createProject(named name: String) async throws -> Project {
        var request = Request(op: .saveProject)
        request.title = name
        guard let project = try await call(request).project else { throw KatusError("the engine made no project") }
        await refresh(.projects)
        return project
    }

    func rename(_ project: Project, to name: String) async throws {
        var request = Request(op: .saveProject)
        request.projectID = project.id
        request.title = name
        _ = try await call(request)
        await refresh(.projects)
    }

    /// Its jobs stay, outside any project.
    func delete(_ project: Project) async throws {
        var request = Request(op: .deleteProject)
        request.projectID = project.id
        _ = try await call(request)
        await refresh([.projects, .jobs])
    }

    /// Puts the job in the project, or takes it out of its project with nil.
    func move(job jobID: String, to projectID: String?) async throws {
        var request = Request(op: .moveJob)
        request.jobID = jobID
        request.projectID = projectID
        if let job = try await call(request).job { upsert(job) }
    }

    /// Moves without waiting, reporting a failure as an alert.
    func moveLater(job jobID: String, to projectID: String?) {
        Task {
            do {
                try await move(job: jobID, to: projectID)
            } catch {
                actionError = "Could not move the job: \(error.localizedDescription)"
            }
        }
    }
}
