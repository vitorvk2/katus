import Darwin
import Foundation
import Synchronization

/// The long-lived processes the engine started, and what they started in turn. Agents run their
/// tools (test runners, dev servers) as children of their own; stopping only the agent would leave
/// those running with nobody watching them.
public enum ProcessTree {
    /// Each tracked process with the signal that asks it to stop: shells ignore SIGTERM but end on SIGHUP.
    private static let live = Mutex<[pid_t: Int32]>([:])
    /// Where the engine keeps the list, so the next one can stop what a crashed engine left running.
    private static let ledger = Mutex<URL?>(nil)

    static func track(_ pid: pid_t, stopSignal: Int32 = SIGTERM) {
        guard pid > 0 else { return }
        let all = live.withLock { $0[pid] = stopSignal; return $0 }
        save(all)
    }

    static func untrack(_ pid: pid_t) {
        let all = live.withLock { $0[pid] = nil; return $0 }
        save(all)
    }

    /// Keeps the list of tracked processes in `file`. Only the engine does; tests and the CLI do not.
    public static func keepLedger(at file: URL) {
        ledger.withLock { $0 = file }
    }

    /// One line per process: its pid, the signal that stops it and when it started, which tells it
    /// apart from a later process that got the same pid.
    private static func save(_ all: [pid_t: Int32]) {
        ledger.withLock { file in
            guard let file else { return }
            let lines = all.compactMap { pid, signal in startTime(of: pid).map { "\(pid) \(signal) \($0)" } }
            try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// Stops the agents and terminals a previous engine left behind when it died without cleaning up
    /// (a crash, `kill -9`): they would keep working with nobody guarding them. Returns how many.
    public static func stopLeftovers(in file: URL) -> Int {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return 0 }
        var stopped = 0
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ").compactMap { Int64($0) }
            guard fields.count == 3, let pid = pid_t(exactly: fields[0]), let signal = Int32(exactly: fields[1]),
                  startTime(of: pid) == UInt64(fields[2]) else { continue }
            stop(pid, signal: signal, grace: 2)
            stopped += 1
        }
        try? FileManager.default.removeItem(at: file)
        return stopped
    }

    /// Every process below `pid`, children before their own children. Collected before anything is
    /// signalled: once a parent dies its children move to launchd and cannot be found from it anymore.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var found: [pid_t] = []
        var next = [pid]
        while let parent = next.popLast() {
            let children = Self.children(of: parent).filter { !found.contains($0) && $0 != pid }
            found += children
            next += children
        }
        return found
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        let count = proc_listchildpids(pid, nil, 0)
        guard count > 0 else { return [] }
        // Room for children started between the two calls.
        var buffer = [pid_t](repeating: 0, count: Int(count) + 16)
        let filled = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        return Array(buffer.prefix(Int(max(0, filled)))).filter { $0 > 0 }
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    /// Asks the process and everything under it to stop, and kills whatever is still there after `grace`.
    /// Each child the engine starts leads its own process group, so the group reaches what already
    /// lost its parent too (a server started in the background by a shell that has exited).
    static func stop(_ pid: pid_t, signal: Int32 = SIGTERM, grace: TimeInterval) {
        guard pid > 0 else { return }
        let tree = [pid] + descendants(of: pid)
        for member in tree { kill(member, signal) }
        kill(-pid, signal)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            for member in tree where isAlive(member) { kill(member, SIGKILL) }
            kill(-pid, SIGKILL)
        }
    }

    /// Stops every tracked tree before the engine exits, waiting at most `grace` before killing the rest.
    public static func stopAll(grace: TimeInterval) {
        let roots = live.withLock { $0 }
        guard !roots.isEmpty else { return }
        var everyone: [pid_t] = []
        for (pid, stopSignal) in roots {
            let tree = [pid] + descendants(of: pid)
            everyone += tree
            for member in tree { kill(member, stopSignal) }
            kill(-pid, stopSignal)
        }
        let deadline = Date.now.addingTimeInterval(grace)
        while Date.now < deadline, everyone.contains(where: isAlive) { usleep(50_000) }
        for member in everyone where isAlive(member) { kill(member, SIGKILL) }
        for pid in roots.keys { kill(-pid, SIGKILL) }
    }
}
