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

public enum ChildProcess {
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
                if !chunk.isEmpty { stderrTail.append(chunk) }
            }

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
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        process.waitUntilExit()
                        done.resume()
                    }
                }
                err.fileHandleForReading.readabilityHandler = nil
                // Keeps the pipe (and so the descriptor being read) alive until the child is gone.
                withExtendedLifetime(out) {}
                if process.terminationStatus == 0 || Task.isCancelled {
                    continuation.finish()
                } else {
                    continuation.finish(throwing: ProcessFailure(exitCode: process.terminationStatus, stderr: stderrTail.text))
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
