import Darwin
import Foundation

/// The way from the sandbox to Katus's tools. Containers reach it at `host.docker.internal` on its
/// port, which listens on the Mac's loopback only, so nothing else on the network can. A connection
/// opens with the token of a run Katus started and gets a `katus mcp` serving that run's job; any
/// other connection is closed at once.
public final class SandboxBridge: @unchecked Sendable {
    public typealias Command = @Sendable (_ job: String, _ run: String, _ orchestrator: Bool)
        -> (executable: String, arguments: [String], environment: [String: String])

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var listening = 0
    private var runs: [String: (job: String, run: String, orchestrator: Bool)] = [:]
    private let command: Command

    public init(command: @escaping Command) {
        self.command = command
    }

    /// The port it listens on; 0 while it is off.
    public var port: Int { lock.withLock { listening } }

    public func start(port: Int) throws {
        stop()
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw KatusError("The sandbox bridge could not open a socket.") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(clamping: port).bigEndian)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw KatusError("Port \(port) is taken, so the sandbox bridge is off. Pick another port in Settings.")
        }
        lock.withLock {
            listener = fd
            listening = port
        }
        Thread.detachNewThread { [weak self] in self?.accept(on: fd) }
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            defer {
                listener = -1
                listening = 0
            }
            return listener
        }
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    /// A token for one run; it opens the bridge to that run's job until it is withdrawn. A conductor's
    /// token also opens the tools to delegate.
    public func register(job: String, run: String, orchestrator: Bool = false) -> String {
        let token = UUID().uuidString + UUID().uuidString
        lock.withLock { runs[token] = (job, run, orchestrator) }
        return token
    }

    public func withdraw(_ token: String) {
        _ = lock.withLock { runs.removeValue(forKey: token) }
    }

    private func accept(on fd: Int32) {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR || errno == ECONNABORTED { continue }
                if errno == EMFILE || errno == ENFILE {
                    Thread.sleep(forTimeInterval: 0.5)
                    continue
                }
                return
            }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        // The token comes first, within a few seconds.
        var wait = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var line = [UInt8]()
        var byte: UInt8 = 0
        while line.count < 256, read(client, &byte, 1) == 1, byte != 10 { line.append(byte) }
        let token = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let owner = lock.withLock({ runs[token] }) else {
            Log.warn("sandbox bridge: refused a connection without a valid token")
            return
        }
        wait = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))

        let spec = command(owner.job, owner.run, owner.orchestrator)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: spec.executable)
        process.arguments = spec.arguments
        process.environment = spec.environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            Log.warn("sandbox bridge: could not start the tools: \(error.localizedDescription)")
            return
        }
        let writer = input.fileHandleForWriting
        Thread.detachNewThread {
            Self.pump(from: client, to: writer.fileDescriptor)
            try? writer.close()
        }
        Self.pump(from: output.fileHandleForReading.fileDescriptor, to: client)
        shutdown(client, SHUT_RDWR)
        if process.isRunning { process.terminate() }
    }

    /// Copies bytes until the source closes or the destination stops taking them.
    static func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            var sent = 0
            while sent < count {
                let written = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + sent, count - sent) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return }
                sent += written
            }
        }
    }
}
