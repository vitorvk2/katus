import Foundation
import SwiftTerm

public enum TerminalKind: String, Codable, Sendable {
    /// A command the conductor (or the user) runs and keeps an eye on: a dev server, tests in watch mode.
    case shell
    /// An agent's session continued by hand in its interactive CLI.
    case takeOver
}

/// A terminal as the app and the conductor see it.
public struct TerminalInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var jobID: String
    public var title: String
    public var command: String
    public var cwd: String
    public var kind: TerminalKind
    /// The agent whose session a take over continues.
    public var destination: Destination?
    public var running: Bool
    public var exitCode: Int32?
    public var startedAt: Date
}

/// A pseudo terminal owned by the engine, so it outlives the app window and the conductor can
/// read it. Output is kept twice: raw, for the app to replay into its terminal view, and through a
/// headless emulator, so `text` returns the screen as a person would read it.
final class TerminalSession: @unchecked Sendable {
    /// Raw output kept for replay when a view attaches.
    static let backlogLimit = 1_000_000
    /// Lines of text kept once the program is gone and its emulator is freed.
    static let finalLines = 2000

    private let lock = NSLock()
    private var info: TerminalInfo
    private var process: LocalProcess!
    /// Freed when the program exits (its scrollback can take megabytes); `finalText` keeps the end of it.
    private var emulator: Terminal?
    private var finalText = ""
    private var backlog = Data()
    private var sequence = 0
    private let queue: DispatchQueue
    private let onOutput: (TerminalSession, Data, Int) -> Void
    private let onExit: (TerminalInfo) -> Void
    private let bridge = Bridge()
    private var monitor: DispatchSourceProcess?
    private var finished = false

    /// `size` starts the terminal at its tile's size, so what it prints first is laid out right.
    init(info: TerminalInfo, size: (cols: Int, rows: Int)? = nil,
         onOutput: @escaping (TerminalSession, Data, Int) -> Void, onExit: @escaping (TerminalInfo) -> Void) {
        self.info = info
        self.onOutput = onOutput
        self.onExit = onExit
        self.queue = DispatchQueue(label: "dev.katus.terminal.\(info.id)")
        bridge.session = self
        let cols = max(20, size?.cols ?? 120), rows = max(4, size?.rows ?? 36)
        emulator = Terminal(delegate: bridge, options: TerminalOptions(cols: cols, rows: rows, scrollback: 5000))
        process = LocalProcess(delegate: bridge, dispatchQueue: queue)
    }

    var snapshot: TerminalInfo { lock.withLock { info } }
    /// The shell (or the command it became), for tests.
    var pid: pid_t { process.shellPid }
    var id: String { info.id }

    /// Runs `command` through a login shell, so it finds what the user's terminal finds.
    /// An empty command is an interactive shell, started directly rather than from another one.
    func start(environment: [String: String]) {
        var env = environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        // No end-of-line mark: a shell reflowed into a narrower tile would leave zsh's "%" behind.
        if info.command.isEmpty { env["PROMPT_EOL_MARK"] = "" }
        let variables = env.map { "\($0.key)=\($0.value)" }
        // SwiftTerm forks without closing the engine's descriptors (database, pipes, sockets),
        // so they are all marked to close when the shell starts.
        for fd in 3..<min(getdtablesize(), 10_240) { UnixSocket.closeOnExec(fd) }
        // Terminals start from the engine's pool threads, which block signals, and a child keeps its
        // parent's blocked signals across exec: everything run in the terminal would ignore SIGTERM
        // and friends. The thread's mask is cleared while the shell is forked.
        var none = sigset_t(), blocked = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &blocked)
        process.startProcess(executable: "/bin/zsh", args: info.command.isEmpty ? ["-l"] : ["-l", "-c", info.command],
                             environment: variables, currentDirectory: info.cwd)
        pthread_sigmask(SIG_SETMASK, &blocked, nil)
        let pid = process.shellPid
        guard pid > 0 else {
            exited(nil)
            return
        }
        ProcessTree.track(pid, stopSignal: SIGHUP)
        // SwiftTerm arms its own exit monitor before giving it a handler, so a command that ends at once
        // can go unnoticed. This one has its handler first, and a check right after catches an early exit.
        let monitor = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        monitor.setEventHandler { [weak self] in self?.reap(pid) }
        monitor.activate()
        self.monitor = monitor
        queue.async { [weak self] in self?.reap(pid) }
    }

    /// Reports the exit once the child is gone. Output still in flight gets a moment to arrive first.
    private func reap(_ pid: pid_t) {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        guard result == pid || (result == -1 && errno == ECHILD) else { return }
        let code: Int32? = result == pid && status & 0x7f == 0 ? (status >> 8) & 0xff : nil
        ProcessTree.untrack(pid)
        monitor?.cancel()
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.exited(code) }
    }

    func write(_ data: Data) {
        process.send(data: ArraySlice([UInt8](data)))
    }

    func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        queue.async { [self] in
            emulator?.resize(cols: cols, rows: rows)
            var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
            if process.running { _ = ioctl(process.childfd, TIOCSWINSZ, &size) }
        }
    }

    /// The raw output so far and the sequence number of its last chunk.
    func replay() -> (Data, Int) {
        lock.withLock { (backlog, sequence) }
    }

    /// The last `lines` lines of the screen and scrollback, as plain text.
    func text(lines: Int) -> String {
        queue.sync { screenText(lines: lines) }
    }

    /// Runs on `queue`.
    private func screenText(lines: Int) -> String {
        guard let emulator else {
            return finalText.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
        }
        let all = String(decoding: emulator.getBufferAsData(), as: UTF8.self)
        let rows = all.split(separator: "\n", omittingEmptySubsequences: false)
        var trimmed = rows[...]
        while let last = trimmed.last, last.trimmingCharacters(in: .whitespaces).isEmpty { trimmed = trimmed.dropLast() }
        return trimmed.suffix(lines).joined(separator: "\n")
    }

    /// Hangs up, as closing a terminal window does: interactive shells ignore SIGTERM but end on
    /// SIGHUP. What the shell started gets it too, and anything still alive a second later is killed.
    func terminate() {
        guard snapshot.running else { return }
        ProcessTree.stop(process.shellPid, signal: SIGHUP, grace: 1)
    }

    fileprivate func received(_ bytes: ArraySlice<UInt8>) {
        emulator?.feed(buffer: bytes)
        let data = Data(bytes)
        let number: Int = lock.withLock {
            backlog.append(data)
            // A copy, not a slice: a slice would keep the whole buffer alive and growing.
            if backlog.count > Self.backlogLimit {
                backlog = backlog.subdata(in: (backlog.endIndex - Self.backlogLimit / 2)..<backlog.endIndex)
            }
            sequence += 1
            return sequence
        }
        onOutput(self, data, number)
    }

    fileprivate func exited(_ code: Int32?) {
        let ended: TerminalInfo? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            info.running = false
            info.exitCode = code
            return info
        }
        guard let ended else { return }
        queue.async { [self] in
            finalText = screenText(lines: Self.finalLines)
            emulator = nil
            // SwiftTerm closes the pseudo terminal only when told to; the shell is already gone.
            process.terminate()
        }
        onExit(ended)
    }

    fileprivate func windowSize() -> winsize {
        winsize(ws_row: UInt16(emulator?.rows ?? 36), ws_col: UInt16(emulator?.cols ?? 120), ws_xpixel: 0, ws_ypixel: 0)
    }

    fileprivate func answer(_ data: ArraySlice<UInt8>) {
        process.send(data: data)
    }

    /// SwiftTerm's delegates are class-bound protocols; this keeps the session itself free of them.
    private final class Bridge: LocalProcessDelegate, TerminalDelegate {
        weak var session: TerminalSession?

        // Exits are reported by the session's own monitor.
        func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}
        func dataReceived(slice: ArraySlice<UInt8>) { session?.received(slice) }
        func getWindowSize() -> winsize { session?.windowSize() ?? winsize() }
        // Replies the emulator owes the program, like cursor position reports.
        func send(source: Terminal, data: ArraySlice<UInt8>) { session?.answer(data) }
    }
}
