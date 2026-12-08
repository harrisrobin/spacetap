import Darwin
import Foundation

/// Reads the process table: a process's parent and its name. The names are
/// only compared here and never leave the Mac.
public enum AgentProcesses {
    /// A process's parent, or nil when it is gone.
    public static func parent(of pid: Int32) -> Int32? {
        info(pid).map { $0.kp_eproc.e_ppid }
    }

    /// A process's short name, or nil when it is gone.
    public static func name(of pid: Int32) -> String? {
        guard var process = info(pid) else { return nil }
        return withUnsafeBytes(of: &process.kp_proc.p_comm) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    public static func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// The process and every process above it, nearest first, up to but not
    /// including launchd.
    public static func lineage(of pid: Int32, parent: (Int32) -> Int32? = parent(of:)) -> [Int32] {
        var result: [Int32] = []
        var current: Int32? = pid
        while let pid = current, pid > 1, result.count < 64, !result.contains(pid) {
            result.append(pid)
            current = parent(pid)
        }
        return result
    }

    /// The agent behind a hook: the nearest process above `spacetap` that is
    /// not a shell, since an agent runs each hook through one.
    public static func hookOwner(
        startingAt pid: Int32 = getppid(), parent: (Int32) -> Int32? = parent(of:), name: (Int32) -> String? = name(of:)
    ) -> Int32? {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "login", "timeout"]
        return lineage(of: pid, parent: parent).first { !shells.contains(name($0)?.lowercased() ?? "") }
    }

    private static func info(_ pid: Int32) -> kinfo_proc? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &process, &size, nil, 0) == 0, size > 0 else { return nil }
        return process
    }
}
