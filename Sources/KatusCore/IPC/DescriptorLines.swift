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

        var pending: [UInt8] = []
        /// Bytes of `pending` already searched: a long line arriving in many reads is scanned once.
        var scanned = 0
        var chunk = [UInt8](repeating: 0, count: 65_536)
        func emitLines() {
            var start = 0
            pending.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var from = scanned
                while from < raw.count, let hit = memchr(base + from, 0x0A, raw.count - from) {
                    let newline = base.distance(to: UnsafeRawPointer(hit))
                    var end = newline
                    if end > start, raw[end - 1] == 0x0D { end -= 1 }
                    if end > start {
                        continuation.yield(String(decoding: UnsafeRawBufferPointer(rebasing: raw[start..<end]), as: UTF8.self))
                    }
                    start = newline + 1
                    from = start
                }
            }
            if start > 0 { pending.removeFirst(start) }
            scanned = pending.count
        }

        source.setEventHandler {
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
        // A reader stopped from outside (a connection closed) ends its stream too, so nobody waits on it.
        source.setCancelHandler {
            continuation.finish()
            onCancel()
        }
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
