import Darwin
import Foundation

/// Thin, allocation-light wrappers around libproc and sysctl.
enum LibProc {
    struct BSDInfo {
        let pid: pid_t
        let ppid: pid_t
        let uid: uid_t
        /// Short command name (p_comm, at most 16 bytes).
        let comm: String
        let startTime: Date
        /// Controlling terminal device (resolve with `tty`; that costs a lookup).
        let ttyDevice: UInt32

        /// Controlling terminal, e.g. "/dev/ttys003".
        var tty: String? { LibProc.ttyName(ttyDevice) }
    }

    /// PIDs of all processes owned by `uid`.
    static func pids(ownedBy uid: uid_t) -> [pid_t] {
        let type = UInt32(PROC_UID_ONLY)
        let needed = proc_listpids(type, uid, nil, 0)
        guard needed > 0 else { return [] }
        // Leave headroom for processes spawned between the two calls.
        let capacity = Int(needed) / MemoryLayout<pid_t>.stride + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let filled = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(type, uid, buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return [] }
        let count = min(Int(filled) / MemoryLayout<pid_t>.stride, capacity)
        return pids[0..<count].filter { $0 > 0 }
    }

    static func bsdInfo(_ pid: pid_t) -> BSDInfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)
            + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
        return BSDInfo(
            pid: pid,
            ppid: pid_t(info.pbi_ppid),
            uid: info.pbi_uid,
            comm: cString(fromTuple: info.pbi_comm),
            startTime: start,
            ttyDevice: info.e_tdev
        )
    }

    fileprivate static func ttyName(_ device: UInt32) -> String? {
        guard device != UInt32.max, device != 0, let name = devname(dev_t(bitPattern: device), S_IFCHR) else { return nil }
        let string = String(cString: name)
        return string.isEmpty || string.hasPrefix("?") ? nil : "/dev/" + string
    }

    /// Parent PID and short name. Unlike `bsdInfo`, this also works for
    /// processes owned by root (such as `/usr/bin/login` between Terminal and
    /// the shell), so the origin walk can pass through them.
    static func parent(of pid: pid_t) -> (ppid: pid_t, comm: String)? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return (pid_t(info.pbsi_ppid), cString(fromTuple: info.pbsi_comm))
    }

    /// Full path of the executable.
    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Current working directory.
    static func cwd(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = cString(fromTuple: info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    /// argv of a process (KERN_PROCARGS2). Empty if unavailable.
    static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }

        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = MemoryLayout<Int32>.size
        // Skip the saved executable path and the NUL padding after it.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }

        var args: [String] = []
        args.reserveCapacity(max(argc, 0))
        var start = index
        while index < size, args.count < argc {
            if buffer[index] == 0 {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Decodes a fixed-size C char array imported as a tuple.
    private static func cString<T>(fromTuple tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: UnsafeBufferPointer(rebasing: bytes[0..<end]), as: UTF8.self)
        }
    }
}
