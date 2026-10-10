import KatusCore
import SwiftUI

/// Projects: folders the user keeps jobs in.
extension AppModel {
    /// By when they started, so a project's rows keep their place as its jobs run (see `JobGroup`).
    func jobs(in project: Project) -> [Job] {
        jobs.filter { $0.projectID == project.id }.sorted { $0.createdAt > $1.createdAt }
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

    func rename(job jobID: String, to title: String) async throws {
        var request = Request(op: .renameJob)
        request.jobID = jobID
        request.title = title
        if let job = try await call(request).job { upsert(job) }
    }

    /// Where the job's agents work from now on; nil gives it a folder of its own.
    func setFolder(job jobID: String, to path: String?) {
        Task {
            var request = Request(op: .setJobFolder)
            request.jobID = jobID
            request.path = path
            do {
                if let job = try await call(request).job { upsert(job) }
            } catch {
                actionError = "Could not change the folder: \(error.localizedDescription)"
            }
        }
    }

    /// Moves the job to Recently Deleted; it can be restored for a week.
    func delete(job jobID: String) {
        if selection == .job(jobID) { selection = .newJob }
        Task {
            var request = Request(op: .deleteJob)
            request.jobID = jobID
            do {
                _ = try await call(request)
            } catch {
                actionError = "Could not delete the job: \(error.localizedDescription)"
            }
            await refresh(.jobs)
        }
    }

    func restore(job jobID: String) {
        Task {
            var request = Request(op: .restoreJob)
            request.jobID = jobID
            do {
                _ = try await call(request)
            } catch {
                actionError = "Could not restore the job: \(error.localizedDescription)"
            }
            await refresh(.jobs)
        }
    }

    /// Removes a job in Recently Deleted for good.
    func purge(job jobID: String) {
        Task {
            var request = Request(op: .purgeJob)
            request.jobID = jobID
            do {
                _ = try await call(request)
            } catch {
                actionError = "Could not delete the job: \(error.localizedDescription)"
            }
            await refresh(.jobs)
        }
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
