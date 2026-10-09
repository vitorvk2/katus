import Foundation

/// Newline-delimited text from a file descriptor, read with a dispatch source.
///
/// Foundation's `FileHandle.bytes` funnels every handle in the process through one
/// serial queue that does blocking reads, so a single idle socket or quiet child
/// process stalls every other reader. Here each descriptor is non-blocking and only
/// read when the kernel says data is there.
final class DescriptorLines: @unchecked Sendable {
    let stream: AsyncThrowingStream<String, Error>
    private let source: DispatchSourceRead

    init(fd: Int32, onCancel: @escaping @Sendable () -> Void = {}) {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "dev.katus.lines"))
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        self.source = source
        self.stream = stream

        var pending = Data()
        func emitLines() {
            while let newline = pending.firstIndex(of: 0x0A) {
                var line = pending[pending.startIndex..<newline]
                if line.last == 0x0D { line = line.dropLast() }
                if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                pending.removeSubrange(pending.startIndex...newline)
            }
        }

        source.setEventHandler {
            var chunk = [UInt8](repeating: 0, count: 65_536)
            var ended = false
            while true {
                let count = read(fd, &chunk, chunk.count)
                if count > 0 {
                    pending.append(contentsOf: chunk[0..<count])
                    continue
                }
                if count < 0 && errno == EINTR { continue }
                if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
                ended = true // 0 is EOF; any other error ends the stream as well
                break
            }
            emitLines()
            if ended {
                if !pending.isEmpty {
                    continuation.yield(String(decoding: pending, as: UTF8.self))
                    pending.removeAll()
                }
                continuation.finish()
                source.cancel()
            }
        }
        source.setCancelHandler(handler: onCancel)
        continuation.onTermination = { _ in source.cancel() }
        source.resume()
    }

    func cancel() {
        source.cancel()
    }
}

/// A file descriptor that is closed exactly once, shared by a connection and its reader.
final class Descriptor: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var closed = false

    init(_ fd: Int32) { self.fd = fd }

    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            Darwin.close(fd)
        }
    }

    /// Runs `body` while the descriptor is guaranteed to stay open.
    func whileOpen<T>(_ body: (Int32) throws -> T) throws -> T {
        try lock.withLock {
            guard !closed else { throw KatusError("connection closed") }
            return try body(fd)
        }
    }
}
