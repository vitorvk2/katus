import KatusCore
import SwiftUI

/// Permission requests and worktree changes: the parts of a job that wait on the user.
extension AppModel {
    func answer(_ approvalID: String, _ answer: ApprovalAnswer) {
        Task {
            var request = Request(op: .answerApproval)
            request.approvalID = approvalID
            request.answer = answer
            do {
                _ = try await call(request)
            } catch {
                actionError = "Could not answer the request: \(error.localizedDescription)"
                await refresh()
            }
        }
    }

    func loadChanges(_ jobID: String) async {
        guard job(jobID)?.worktree != nil else { return }
        var request = Request(op: .changes)
        request.jobID = jobID
        if let loaded = try? await call(request).changes { setChanges(loaded, for: jobID) }
    }

    /// Merges the job's branch into the checkout's branch; the worktree goes away.
    func merge(_ jobID: String, message: String) async throws {
        var request = Request(op: .merge)
        request.jobID = jobID
        request.text = message
        _ = try await call(request)
        setChanges(nil, for: jobID)
        await refresh()
    }

    /// Pushes the branch and opens (or updates) its pull request. Returns the URL.
    @discardableResult
    func openPullRequest(_ jobID: String, title: String) async throws -> String {
        var request = Request(op: .pullRequest)
        request.jobID = jobID
        request.title = title
        let url = try await call(request).text ?? ""
        await refresh()
        return url
    }

    func discard(_ jobID: String) async throws {
        var request = Request(op: .discard)
        request.jobID = jobID
        _ = try await call(request)
        setChanges(nil, for: jobID)
        await refresh()
    }
}
