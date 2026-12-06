#if os(macOS)
import Foundation
import Darwin

/// System-wide single-instance process guard backed by POSIX `flock` lockfiles, PID files,
/// case-insensitive `pgrep -ix` inspection, and optional local TCP port probing.
public enum ProcessSingletonGuard {
    public static func defaultStateDirectoryURL() -> URL {
        AgentIpcConstants.getUserApplicationSupportDirectory()
    }

    /// Executes `body` while holding an exclusive POSIX `flock` on `lockURL`.
    public static func withExclusiveLock<T>(lockURL: URL, _ body: () throws -> T) throws -> T {
        let dir = lockURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            throw RemoteDeskError.ioError("无法打开进程互斥锁文件：\(lockURL.path)（errno \(errno)）")
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }

        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw RemoteDeskError.ioError("无法获取进程互斥锁：\(lockURL.path)（errno \(errno)）")
        }
        return try body()
    }

    /// Returns all running PIDs whose process name matches `processName` case-insensitively (`pgrep -ix`).
    public static func findRunningPids(processNameCaseInsensitive: String) -> [pid_t] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-ix", processNameCaseInsensitive]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else {
                return []
            }
            return text
                .split(whereSeparator: { $0.isNewline || $0.isWhitespace })
                .compactMap { Int32($0) }
                .filter { $0 > 1 }
                .sorted()
        } catch {
            return []
        }
    }

    public static func readPidFile(at pidURL: URL) -> pid_t? {
        guard let raw = try? String(contentsOf: pidURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let pid = Int32(raw), pid > 1 else {
            return nil
        }
        return pid
    }

    public static func writePidFile(_ pid: pid_t, to pidURL: URL) {
        let dir = pidURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data("\(pid)\n".utf8).write(to: pidURL, options: .atomic)
    }

    public static func removePidFile(at pidURL: URL) {
        try? FileManager.default.removeItem(at: pidURL)
    }

    public static func isPidAlive(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    /// Returns the executable basename (`comm`) of a live PID via `ps -o comm= -p <pid>`.
    public static func processCommandName(pid: pid_t) -> String? {
        guard pid > 1 else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-o", "comm=", "-p", "\(pid)"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: text).lastPathComponent
        } catch {
            return nil
        }
    }

    /// Returns true if `127.0.0.1:<port>` accepts a TCP connection within `timeoutMs`.
    public static func isLocalTcpPortListening(port: Int, timeoutMs: Int32 = 150) -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return true }
        if errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollRc = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollRc > 0 else { return false }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 && soError == 0 {
            return true
        }
        return false
    }

    /// Terminates the given PIDs cleanly (`SIGTERM`, waiting up to `graceSeconds`, then `SIGKILL`).
    public static func terminatePids(_ pids: [pid_t], graceSeconds: TimeInterval = 2.0) {
        let unique = Array(Set(pids.filter { $0 > 1 }))
        guard !unique.isEmpty else { return }

        for pid in unique {
            _ = kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(graceSeconds)
        while Date() < deadline {
            if unique.allSatisfy({ !isPidAlive($0) }) {
                return
            }
            Thread.sleep(forTimeInterval: 0.08)
        }

        for pid in unique where isPidAlive(pid) {
            _ = kill(pid, SIGKILL)
        }
        Thread.sleep(forTimeInterval: 0.08)
    }

    /// Collects all matching live PIDs from both OS `pgrep -ix` and the PID file (if alive and matching).
    public static func collectActivePids(
        processName: String,
        pidFileURL: URL,
        matchPidFileByProcessName: Bool = true
    ) -> [pid_t] {
        var pids = Set(findRunningPids(processNameCaseInsensitive: processName))
        if let recorded = readPidFile(at: pidFileURL), isPidAlive(recorded) {
            if !matchPidFileByProcessName {
                pids.insert(recorded)
            } else if let comm = processCommandName(pid: recorded),
                      comm.caseInsensitiveCompare(processName) == .orderedSame {
                pids.insert(recorded)
            }
        }
        return pids.sorted()
    }
}
#endif
