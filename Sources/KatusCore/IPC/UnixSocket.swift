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

    /// Binds and listens; the socket file is readable by the current user only.
    static func listen(at path: String) throws -> Int32 {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KatusError("socket() failed: \(String(cString: strerror(errno)))") }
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

    static func accept(_ listener: Int32) -> Int32? {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            if fd >= 0 {
                noSigpipe(fd)
                return fd
            }
            if errno != EINTR { return nil }
        }
    }

    static func connect(to path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KatusError("socket() failed") }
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
    private let handle: FileHandle
    private let writeLock = NSLock()

    init(fd: Int32) {
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    public var lines: AsyncLineSequence<FileHandle.AsyncBytes> { handle.bytes.lines }

    public func send<T: Encodable>(_ value: T) throws {
        var data = try Wire.encoder.encode(value)
        data.append(0x0A)
        writeLock.lock()
        defer { writeLock.unlock() }
        try handle.write(contentsOf: data)
    }

    public func close() {
        try? handle.close()
    }
}
