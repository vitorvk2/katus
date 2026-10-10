import Foundation

/// A thread-safe flag.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var state = false

    var value: Bool {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }
}

public struct ProcessFailure: Error, LocalizedError, Sendable {
    public let exitCode: Int32
    public let stderr: String
    public var errorDescription: String? {
        let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(800)
        return "process exited with code \(exitCode)" + (tail.isEmpty ? "" : ": \(tail)")
    }
}

/// What a pipe printed, read as it arrives so the child never blocks on a full pipe, keeping
/// the last `limit` bytes.
private final class TailBuffer: @unchecked Sendable {
    private var data = Data()
    private let limit: Int
    private let lock = NSLock()
    private var ended = false

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        // A copy, not a slice: a slice would keep the whole buffer alive and growing.
        if data.count > limit { data = data.subdata(in: (data.endIndex - limit)..<data.endIndex) }
    }

    func end() {
        lock.withLock { ended = true }
    }

    /// The output once the pipe closed. The last words of a failing child (a rate limit, say) can
    /// arrive after its exit, so this waits for the end, but no longer than `within`: something the
    /// child left in the background may hold the pipe open.
    func settled(within: Duration = .milliseconds(500)) async -> Data {
        let deadline = ContinuousClock.now + within
        while !lock.withLock({ ended }), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return lock.withLock { data }
    }

    /// Reads stderr as it comes, so a chatty child never blocks on a full pipe.
    func drain(_ pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            // Empty data means EOF; the handler would otherwise keep firing forever.
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                end()
            } else {
                append(chunk)
            }
        }
    }
}

/// Exit status delivered by `terminationHandler`. `waitUntilExit` is avoided on purpose:
/// it spins the calling thread's run loop and, off the main thread, can miss the exit forever.
private final class ExitStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    func finish(_ value: Int32) {
        let pending: [CheckedContinuation<Int32, Never>] = lock.withLock {
            status = value
            defer { waiters = [] }
            return waiters
        }
        for waiter in pending { waiter.resume(returning: value) }
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let ready: Int32? = lock.withLock {
                if let status { return status }
                waiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

public enum ChildProcess {
    /// Runs a short command to completion and returns its exit status, or nil when it
    /// could not start or outlived `timeout` (it is then terminated).
    @discardableResult
    public static func runToEnd(_ process: Process, timeout: TimeInterval = 60) -> Int32? {
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return nil }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        return process.terminationStatus
    }

    /// Runs an executable and yields its stdout line by line. Cancelling the
    /// consumer terminates the process.
    public static func lines(
        executable: String,
        arguments: [String],
        cwd: URL,
        stdin: Data?,
        environment: [String: String]
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = cwd
            process.environment = environment
            let out = Pipe(), err = Pipe(), input = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = input

            let stderrTail = TailBuffer(limit: 16_384)
            stderrTail.drain(err)
            let exit = ExitStatus()
            process.terminationHandler = { finished in
                ProcessTree.untrack(finished.processIdentifier)
                exit.finish(finished.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                continuation.finish(throwing: KatusError("could not start \(executable): \(error.localizedDescription)"))
                return
            }
            ProcessTree.track(process.processIdentifier)

            // Written off the reader so a chatty child can never deadlock on a full pipe.
            DispatchQueue.global().async {
                if let stdin { try? input.fileHandleForWriting.write(contentsOf: stdin) }
                try? input.fileHandleForWriting.close()
            }

            // The pipe owns its descriptor; the reader only reads it.
            let stdout = DescriptorLines(fd: out.fileHandleForReading.fileDescriptor)
            let stopped = Flag()
            // The reader goes on until the child is gone, even when the consumer leaves: a child
            // blocked on a full stdout could not stop.
            Task {
                do {
                    for try await line in stdout.stream {
                        continuation.yield(line)
                    }
                } catch {}
                let status = await exit.wait()
                let stderr = String(decoding: await stderrTail.settled(), as: UTF8.self)
                err.fileHandleForReading.readabilityHandler = nil
                // Keeps the pipe (and so the descriptor being read) alive until the child is gone.
                withExtendedLifetime(out) {}
                if status == 0 || stopped.value {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: ProcessFailure(exitCode: status, stderr: stderr))
                }
            }

            continuation.onTermination = { _ in
                guard process.isRunning else { return }
                stopped.value = true
                ProcessTree.stop(process.processIdentifier, grace: 3)
            }
        }
    }
}

/// Everything a short command printed, for callers that need the exact output (git diffs).
public struct ProcessOutput: Sendable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
}

extension ChildProcess {
    /// Runs a command to completion off the cooperative pool, keeping stdout and stderr whole.
    /// The process is terminated when it outlives `timeout` or the caller is cancelled.
    public static func output(
        executable: String,
        arguments: [String],
        cwd: URL,
        environment: [String: String] = SystemEnv.forChildren(),
        timeout: Duration = .seconds(120)
    ) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let stdout = TailBuffer(limit: .max), stderr = TailBuffer(limit: 1_000_000)
        stdout.drain(out)
        stderr.drain(err)
        let exit = ExitStatus()
        process.terminationHandler = { finished in exit.finish(finished.terminationStatus) }
        do {
            try process.run()
        } catch {
            throw KatusError("could not start \(executable): \(error.localizedDescription)")
        }
        let pid = process.processIdentifier
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            ProcessTree.stop(pid, grace: 2)
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            let status = await exit.wait()
            // Something the command left in the background (a hook, an ssh helper) can hold the pipes
            // open after it exits; what it printed by then is enough.
            let result = ProcessOutput(status: status,
                                       stdout: String(decoding: await stdout.settled(within: .seconds(2)), as: UTF8.self),
                                       stderr: String(decoding: await stderr.settled(within: .seconds(2)), as: UTF8.self))
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            try Task.checkCancellation()
            return result
        } onCancel: {
            ProcessTree.stop(pid, grace: 2)
        }
    }
}

/// A long-lived child that talks in JSON lines both ways, like the Codex app server.
/// Stdout arrives through `lines`; `send` writes a line to its stdin.
final class DuplexProcess: @unchecked Sendable {
    let lines: AsyncThrowingStream<String, Error>
    private let process: Process
    private let input: FileHandle
    private let lock = NSLock()
    private var inputClosed = false
    private let exit = ExitStatus()
    /// Set once Katus asked the child to go; however it exits after that is not a failure.
    private let stopped = Flag()

    init(executable: String, arguments: [String], cwd: URL, environment: [String: String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = environment
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = stdin

        // Drained all the time: the app server logs there, and a full pipe would block it.
        let stderrTail = TailBuffer(limit: 16_384)
        stderrTail.drain(err)
        let exit = self.exit
        let stopped = self.stopped
        process.terminationHandler = { finished in
            ProcessTree.untrack(finished.processIdentifier)
            exit.finish(finished.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            throw KatusError("could not start \(executable): \(error.localizedDescription)")
        }
        ProcessTree.track(process.processIdentifier)
        self.process = process
        self.input = stdin.fileHandleForWriting

        let stdout = DescriptorLines(fd: out.fileHandleForReading.fileDescriptor)
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        // The reader goes on until the child exits, even with nobody listening: a child blocked
        // on a full stdout would never get to stop.
        Task {
            do {
                for try await line in stdout.stream { continuation.yield(line) }
            } catch {}
            let status = await exit.wait()
            let stderr = String(decoding: await stderrTail.settled(), as: UTF8.self)
            err.fileHandleForReading.readabilityHandler = nil
            withExtendedLifetime(out) {}
            if status == 0 || stopped.value {
                continuation.finish()
            } else {
                continuation.finish(throwing: ProcessFailure(exitCode: status, stderr: stderr))
            }
        }
        self.lines = stream
    }

    /// Returns once the child is gone.
    func exited() async {
        _ = await exit.wait()
    }

    func send(_ line: String) throws {
        try lock.withLock {
            guard !inputClosed else { throw KatusError("the process input is closed") }
            try input.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    /// Closing stdin asks the child to exit; if it is still around after `grace`, it is terminated
    /// together with what it started.
    func shutdown(grace: TimeInterval = 5) {
        stopped.value = true
        lock.withLock {
            guard !inputClosed else { return }
            inputClosed = true
            try? input.close()
        }
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            guard process.isRunning else { return }
            ProcessTree.stop(process.processIdentifier, grace: 3)
        }
    }
}
