import Foundation

/// Runs git with the login PATH, so the user's git (and its config) is the one used.
enum Git {
    @discardableResult
    static func run(_ arguments: [String], in directory: URL, environment: [String: String] = [:]) async throws -> String {
        var env = SystemEnv.forChildren()
        env.merge(environment) { $1 }
        let result = try await ChildProcess.output(executable: "/usr/bin/env", arguments: ["git"] + arguments,
                                                   cwd: directory, environment: env)
        guard result.status == 0 else {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw KatusError(message.isEmpty ? "git \(arguments.first ?? "") failed" : message)
        }
        return result.stdout
    }

    static func line(_ arguments: [String], in directory: URL) async throws -> String {
        try await run(arguments, in: directory).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func succeeds(_ arguments: [String], in directory: URL) async -> Bool {
        (try? await run(arguments, in: directory)) != nil
    }

    /// `gh`, GitHub's CLI, for pull requests.
    static func gh(_ arguments: [String], in directory: URL) async throws -> String {
        let result = try await ChildProcess.output(executable: "/usr/bin/env", arguments: ["gh"] + arguments,
                                                   cwd: directory, timeout: .seconds(180))
        guard result.status == 0 else {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw KatusError(message.isEmpty ? "gh \(arguments.first ?? "") failed" : message)
        }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
