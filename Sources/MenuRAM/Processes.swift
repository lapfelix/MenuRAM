import AppKit
import Darwin

struct ProcessMemory {
    var pid: pid_t
    /// Physical footprint, the number Activity Monitor shows in its Memory column.
    var footprint: UInt64
}

enum Processes {
    static func top(_ limit: Int) -> [ProcessMemory] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard found > 0 else { return [] }

        var top: [ProcessMemory] = []
        top.reserveCapacity(limit + 1)
        var info = rusage_info_v4()
        for pid in pids.prefix(Int(found)) where pid > 0 {
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard status == 0 else { continue }
            let footprint = info.ri_phys_footprint
            if top.count == limit, let last = top.last, footprint <= last.footprint { continue }
            let index = top.firstIndex { footprint > $0.footprint } ?? top.endIndex
            top.insert(ProcessMemory(pid: pid, footprint: footprint), at: index)
            if top.count > limit { top.removeLast() }
        }
        return top
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return string(from: buffer)
    }

    private static func string(from buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func name(of pid: pid_t, path: String?) -> String {
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return name
        }
        var buffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 {
            let name = string(from: buffer)
            // proc_name truncates long names; the path keeps the full one.
            if let path, let last = path.split(separator: "/").last, last.hasPrefix(name) { return String(last) }
            return name
        }
        return path.flatMap { $0.split(separator: "/").last.map(String.init) } ?? "pid \(pid)"
    }

    /// The app's icon, or the enclosing bundle's for helpers inside an .app.
    static func icon(of pid: pid_t, path: String?) -> NSImage {
        if let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        if let path, let range = path.range(of: ".app/") {
            return NSWorkspace.shared.icon(forFile: String(path[..<range.lowerBound]) + ".app")
        }
        return NSWorkspace.shared.icon(forFile: path ?? "/bin/sh")
    }
}
