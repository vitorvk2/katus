import Foundation

public struct ProcessFailure: Error, LocalizedError, Sendable {
    public let exitCode: Int32
    public let stderr: String
    public var errorDescription: String? {
        let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(800)
        return "process exited with code \(exitCode)" + (tail.isEmpty ? "" : ": \(tail)")
    }
}

/// Thread-safe tail buffer for stderr.
private final class TailBuffer: @unchecked Sendable {
    private var data = Data()
    private let limit: Int
    private let lock = NSLock()

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > limit { data = data.suffix(limit) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Exit status delivered by `terminationHandler`. `waitUntilExit` is avoided on purpose:
/// it spins the calling thread's run loop and, off the main thread, can miss the exit forever.
private final class ExitStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var waiter: CheckedContinuation<Int32, Never>?

    func finish(_ value: Int32) {
        let pending: CheckedContinuation<Int32, Never>? = lock.withLock {
            status = value
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(returning: value)
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let ready: Int32? = lock.withLock {
                if let status { return status }
                waiter = continuation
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
            err.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                // Empty data means EOF; the handler would otherwise keep firing forever.
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stderrTail.append(chunk)
                }
            }
            let exit = ExitStatus()
            process.terminationHandler = { finished in exit.finish(finished.terminationStatus) }

            do {
                try process.run()
            } catch {
                continuation.finish(throwing: KatusError("could not start \(executable): \(error.localizedDescription)"))
                return
            }

            // Written off the reader so a chatty child can never deadlock on a full pipe.
            DispatchQueue.global().async {
                if let stdin { try? input.fileHandleForWriting.write(contentsOf: stdin) }
                try? input.fileHandleForWriting.close()
            }

            // The pipe owns its descriptor; the reader only stops reading it.
            let stdout = DescriptorLines(fd: out.fileHandleForReading.fileDescriptor)
            let reader = Task {
                do {
                    for try await line in stdout.stream {
                        continuation.yield(line)
                    }
                } catch {}
                let status = await exit.wait()
                err.fileHandleForReading.readabilityHandler = nil
                // Keeps the pipe (and so the descriptor being read) alive until the child is gone.
                withExtendedLifetime(out) {}
                if status == 0 || Task.isCancelled {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: ProcessFailure(exitCode: status, stderr: stderrTail.text))
                }
            }

            continuation.onTermination = { _ in
                reader.cancel()
                stdout.cancel()
                guard process.isRunning else { return }
                process.terminate()
                let pid = process.processIdentifier
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                    if process.isRunning { kill(pid, SIGKILL) }
                }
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
        let exit = ExitStatus()
        process.terminationHandler = { finished in exit.finish(finished.terminationStatus) }
        do {
            try process.run()
        } catch {
            throw KatusError("could not start \(executable): \(error.localizedDescription)")
        }
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            process.terminate()
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            async let stdout = readAll(out.fileHandleForReading)
            async let stderr = readAll(err.fileHandleForReading)
            let status = await exit.wait()
            let result = ProcessOutput(status: status, stdout: String(decoding: await stdout, as: UTF8.self),
                                       stderr: String(decoding: await stderr, as: UTF8.self))
            try Task.checkCancellation()
            return result
        } onCancel: {
            process.terminate()
        }
    }

    /// Blocking read on a dispatch thread, so the cooperative pool never waits on a pipe.
    private static func readAll(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: handle.readDataToEndOfFile()) }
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
        err.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { stderrTail.append(chunk) }
        }
        let exit = ExitStatus()
        process.terminationHandler = { finished in exit.finish(finished.terminationStatus) }
        do {
            try process.run()
        } catch {
            throw KatusError("could not start \(executable): \(error.localizedDescription)")
        }
        self.process = process
        self.input = stdin.fileHandleForWriting

        let stdout = DescriptorLines(fd: out.fileHandleForReading.fileDescriptor)
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let reader = Task {
            do {
                for try await line in stdout.stream { continuation.yield(line) }
            } catch {}
            let status = await exit.wait()
            err.fileHandleForReading.readabilityHandler = nil
            withExtendedLifetime(out) {}
            if status == 0 || status == SIGTERM {
                continuation.finish()
            } else {
                continuation.finish(throwing: ProcessFailure(exitCode: status, stderr: stderrTail.text))
            }
        }
        continuation.onTermination = { _ in
            reader.cancel()
            stdout.cancel()
        }
        self.lines = stream
    }

    func send(_ line: String) throws {
        try lock.withLock {
            guard !inputClosed else { throw KatusError("the process input is closed") }
            try input.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    /// Closing stdin asks the child to exit; it is terminated if it is still around after `grace`.
    func shutdown(grace: TimeInterval = 5) {
        lock.withLock {
            guard !inputClosed else { return }
            inputClosed = true
            try? input.close()
        }
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}
