import Darwin
import Foundation

/// A running process as seen through libproc (read-only).
public struct ProcessRecord: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var cwd: String?
    public var startedAt: Date?
    /// Bundle identifier of the app whose main executable this process runs; nil for any other process.
    public var bundleID: String?

    public init(pid: Int32, name: String, cwd: String?, startedAt: Date? = nil, bundleID: String? = nil) {
        self.pid = pid
        self.name = name
        self.cwd = cwd
        self.startedAt = startedAt
        self.bundleID = bundleID
    }
}

/// Read-only view of the local process table. Injected so tests never depend on real processes.
public protocol ProcessInspecting: Sendable {
    func isAlive(pid: Int32) -> Bool
    /// Start time of a process, if it is alive.
    func startTime(pid: Int32) -> Date?
    /// Processes whose (libproc, possibly truncated) name satisfies `matching`.
    func processes(matching: @Sendable (String) -> Bool) -> [ProcessRecord]
    /// Paths of regular files currently open by processes whose name satisfies `matching`,
    /// limited to paths under `directory`.
    func openFiles(under directory: String, byProcessesMatching: @Sendable (String) -> Bool) -> Set<String>
    /// Parent process id, if the process is alive.
    func parent(of pid: Int32) -> Int32?
}

extension ProcessInspecting {
    public func parent(of pid: Int32) -> Int32? { nil }
}

public struct LiveProcessTable: ProcessInspecting {
    public init() {}

    public func isAlive(pid: Int32) -> Bool {
        // kill(0) and kill(-1) address process groups, not a process.
        guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return false }
        // A zombie still answers kill(0) until its parent reaps it; it is not running any more.
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status == UInt32(SZOMB) {
            return false
        }
        return true
    }

    public func startTime(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let seconds = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        return Date(timeIntervalSince1970: seconds)
    }

    public func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    public func processes(matching: @Sendable (String) -> Bool) -> [ProcessRecord] {
        allPIDs().compactMap { pid in
            let name = processName(pid)
            guard !name.isEmpty, matching(name) else { return nil }
            return ProcessRecord(pid: pid, name: name, cwd: currentDirectory(pid), startedAt: startTime(pid: pid),
                                 bundleID: bundleIdentifier(pid))
        }
    }

    public func openFiles(under directory: String, byProcessesMatching matching: @Sendable (String) -> Bool) -> Set<String> {
        let prefix = directory.hasSuffix("/") ? directory : directory + "/"
        var result = Set<String>()
        for pid in allPIDs() {
            let name = processName(pid)
            guard !name.isEmpty, matching(name) else { continue }
            for path in openVnodePaths(pid) where path.hasPrefix(prefix) {
                result.insert(path)
            }
        }
        return result
    }

    // MARK: - libproc helpers

    private func allPIDs() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return Array(pids.prefix(Int(filled))).filter { $0 > 0 }
    }

    private func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The bundle identifier of the app when the process runs an app's main executable
    /// (`<name>.app/Contents/MacOS/<executable>`); read from the bundle's Info.plist.
    private func bundleIdentifier(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let range = path.range(of: ".app/Contents/MacOS/", options: .backwards),
              !path[range.upperBound...].contains("/") else { return nil }
        return Bundle(path: String(path[..<range.lowerBound]) + ".app")?.bundleIdentifier
    }

    private func currentDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
    }

    private func openVnodePaths(_ pid: Int32) -> [String] {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard filled > 0 else { return [] }
        var paths: [String] = []
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var vinfo = vnode_fdinfowithpath()
            let vsize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vinfo, vsize) == vsize else { continue }
            let path = withUnsafeBytes(of: vinfo.pvip.vip_path) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            paths.append(path)
        }
        return paths
    }
}

/// Canonical form of a filesystem path for comparisons (resolves `/var` → `/private/var` etc.).
public func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
}

/// True when `path` is `directory` or lies below it (both canonicalised).
public func path(_ path: String, isInside directory: String) -> Bool {
    let p = canonicalPath(path)
    let d = canonicalPath(directory)
    return p == d || p.hasPrefix(d.hasSuffix("/") ? d : d + "/")
}
