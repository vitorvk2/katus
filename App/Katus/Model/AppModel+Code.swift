import KatusCore
import SwiftUI

/// Permission requests and worktree changes: the parts of a job that wait on the user.
extension AppModel {
    func answer(_ approvalID: String, _ answer: ApprovalAnswer) {
        settle(request: approvalID, answer: answer)
        Task {
            var request = Request(op: .answerApproval)
            request.approvalID = approvalID
            request.answer = answer
            do {
                _ = try await call(request)
            } catch {
                // Answered meanwhile (from a notification, the terminal) is what the user wanted anyway.
                if !error.localizedDescription.contains("already answered") {
                    actionError = "Could not answer the request: \(error.localizedDescription)"
                }
                await refresh(.requests)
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
        await refresh(.jobs)
    }

    /// Pushes the branch and opens (or updates) its pull request. Returns the URL.
    @discardableResult
    func openPullRequest(_ jobID: String, title: String) async throws -> String {
        var request = Request(op: .pullRequest)
        request.jobID = jobID
        request.title = title
        let url = try await call(request).text ?? ""
        await refresh(.jobs)
        return url
    }

    func discard(_ jobID: String) async throws {
        var request = Request(op: .discard)
        request.jobID = jobID
        _ = try await call(request)
        setChanges(nil, for: jobID)
        await refresh(.jobs)
    }
}

/// Questions, messages to agents at work, terminals and folder rules.
extension AppModel {
    func answer(question id: String, answers: QuestionAnswers) {
        settle(request: id)
        Task {
            var request = Request(op: .answerQuestion)
            request.questionID = id
            request.answers = answers
            do {
                _ = try await call(request)
            } catch {
                if !error.localizedDescription.contains("already answered") {
                    actionError = "Could not send the answer: \(error.localizedDescription)"
                }
                await refresh(.requests)
            }
        }
    }

    /// Folds the job's conversation into a summary its next turn starts from (`/compact`).
    func compact(_ jobID: String, focus: String?) async throws {
        var request = Request(op: .compact)
        request.jobID = jobID
        request.text = focus
        _ = try await call(request)
    }

    /// A message for an agent at work: the job's own agent, or one the conductor delegated to.
    func message(_ text: String, jobID: String, run: String?, delegated: Bool, attachments: [String]? = nil) async throws {
        var request = Request(op: delegated ? .messageDelegation : .steer)
        request.jobID = jobID
        request.runID = run
        request.text = text
        request.attachments = attachments
        _ = try await call(request)
    }

    func stop(delegation run: String) {
        Task {
            var request = Request(op: .stopDelegation)
            request.runID = run
            _ = try? await call(request)
        }
    }

    func loadTerminals(_ jobID: String) async {
        var request = Request(op: .terminals)
        request.jobID = jobID
        if let list = try? await call(request).terminals { setTerminals(list, for: jobID) }
    }

    /// Continues an agent's session by hand in a terminal of the job.
    func takeOver(jobID: String, run: String?) {
        Task {
            var request = Request(op: .takeOver)
            request.jobID = jobID
            request.runID = run
            do {
                _ = try await call(request)
                await loadTerminals(jobID)
                deskJobs[jobID] = true
            } catch {
                actionError = "Could not open the session: \(error.localizedDescription)"
            }
        }
    }

    /// An interactive login shell in the job's folder, started at the size its tile will have.
    func openShell(jobID: String) {
        let shown = DeskTile.tiles(runs: AgentRun.latestTurn(timeline(jobID)),
                                   terminals: (terminals[jobID] ?? []).filter { !closedTerminals.contains($0.id) })
        let size = DeskTile.terminalSize(tiles: shown.count + 1, in: deskSize)
        Task {
            var request = Request(op: .openTerminal)
            request.jobID = jobID
            request.title = "Shell"
            request.cols = size?.cols
            request.rows = size?.rows
            do {
                _ = try await call(request)
                await loadTerminals(jobID)
            } catch {
                actionError = "Could not open a terminal: \(error.localizedDescription)"
            }
        }
    }

    /// Stops the terminal and has the engine forget it, so it stays closed after a relaunch.
    func close(terminal id: String) {
        closedTerminals.insert(id)
        stop(terminal: id, dismiss: true)
    }

    func stop(terminal id: String, dismiss: Bool = false) {
        Task {
            var request = Request(op: .closeTerminal)
            request.terminalID = id
            request.dismiss = dismiss
            _ = try? await call(request)
        }
    }

    func send(_ bytes: [UInt8], toTerminal id: String) async {
        var request = Request(op: .terminalInput)
        request.terminalID = id
        request.bytes = Data(bytes).base64EncodedString()
        _ = try? await call(request)
    }

    /// The terminal views send sizes one at a time, so they reach the engine in order.
    func resize(terminal id: String, cols: Int, rows: Int) async {
        var request = Request(op: .terminalResize)
        request.terminalID = id
        request.cols = cols
        request.rows = rows
        _ = try? await call(request)
    }

    /// What the terminal printed so far, and the number of its last chunk.
    func replay(terminal id: String) async -> ([UInt8], Int)? {
        var request = Request(op: .terminalReplay)
        request.terminalID = id
        guard let response = try? await call(request), let bytes = response.bytes.flatMap({ Data(base64Encoded: $0) }) else {
            return nil
        }
        return ([UInt8](bytes), response.sequence ?? 0)
    }

    func folderRules() async throws -> [FolderRule] {
        try await call(Request(op: .folderRules)).rules ?? []
    }

    func policy(for folder: String) async throws -> FolderPolicyInfo? {
        var request = Request(op: .folderPolicy)
        request.path = folder
        return try await call(request).policy
    }

    func save(_ rule: FolderRule) async throws {
        var request = Request(op: .saveFolderRule)
        request.rule = rule
        _ = try await call(request)
    }
}
