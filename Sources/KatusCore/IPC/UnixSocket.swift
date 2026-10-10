import Foundation

enum UnixSocket {
    private static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw KatusError("socket path too long: \(path)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            bytes.withUnsafeBytes { dest.copyMemory(from: $0) }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    private static func noSigpipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Children (terminals in particular) must not inherit the engine's sockets: one holding the
    /// listener would keep the socket answering after the engine is gone.
    static func closeOnExec(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC)
    }

    /// Binds and listens; the socket file is readable by the current user only.
    static func listen(at path: String) throws -> Int32 {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KatusError("socket() failed: \(String(cString: strerror(errno)))") }
        closeOnExec(fd)
        var addr = try address(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            close(fd)
            throw KatusError("bind(\(path)) failed: \(String(cString: strerror(errno)))")
        }
        chmod(path, 0o600)
        guard Darwin.listen(fd, 32) == 0 else {
            close(fd)
            throw KatusError("listen() failed: \(String(cString: strerror(errno)))")
        }
        return fd
    }

    /// Waits for the next client. Running out of descriptors or memory is a moment to wait through,
    /// not a reason to stop serving: the engine would stay up with nobody able to reach it.
    static func accept(_ listener: Int32) -> Int32? {
        var short = false
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            if fd >= 0 {
                noSigpipe(fd)
                closeOnExec(fd)
                return fd
            }
            switch errno {
            case EINTR, ECONNABORTED:
                continue
            case EMFILE, ENFILE, ENOBUFS, ENOMEM:
                if !short { Log.error("accept: \(String(cString: strerror(errno))), waiting for descriptors to free up") }
                short = true
                usleep(100_000)
            default:
                return nil
            }
        }
    }

    static func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KatusError("socket() failed") }
        closeOnExec(fd)
        var addr = try address(path)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else {
            close(fd)
            throw KatusError("engine is not running (no socket at \(path)). Start it with `katus daemon` or `katus install`.")
        }
        noSigpipe(fd)
        return fd
    }
}

/// One socket connection exchanging JSON lines.
public final class LineConnection: @unchecked Sendable {
    private let descriptor: Descriptor
    private let lock = NSLock()
    private var reader: DescriptorLines?
    private let writer = DispatchQueue(label: "dev.katus.connection.write")

    init(fd: Int32) {
        descriptor = Descriptor(fd)
    }

    deinit {
        close()
    }

    /// Incoming lines. Call once per connection.
    public func lines() -> AsyncThrowingStream<String, Error> {
        let descriptor = self.descriptor
        let reader = DescriptorLines(fd: descriptor.fd, onCancel: { descriptor.close() })
        lock.withLock { self.reader = reader }
        return reader.stream
    }

    public func send<T: Encodable>(_ value: T) throws {
        var data = try Wire.encoder.encode(value)
        data.append(0x0A)
        try descriptor.whileOpen { fd in try Self.writeAll(fd, data) }
    }

    /// Writes from the connection's own queue: a client slow to read then holds that queue,
    /// never a thread of the pool the engine runs on.
    public func write<T: Encodable>(_ value: T) async throws {
        var data = try Wire.encoder.encode(value)
        data.append(0x0A)
        let descriptor = self.descriptor
        let line = data
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.async {
                continuation.resume(with: Result { try descriptor.whileOpen { fd in try Self.writeAll(fd, line) } })
            }
        }
    }

    public func close() {
        // With a reader running, its cancel handler closes the descriptor once reading has stopped.
        if let reader = lock.withLock({ self.reader }) {
            reader.cancel()
        } else {
            descriptor.close()
        }
    }

    /// The socket is non-blocking once read through `lines()`, so large replies may need several writes.
    private static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base + offset, raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pending = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    guard poll(&pending, 1, 10_000) > 0 else { throw KatusError("socket write timed out") }
                } else {
                    throw KatusError("socket write failed: \(String(cString: strerror(errno)))")
                }
            }
        }
    }
}
