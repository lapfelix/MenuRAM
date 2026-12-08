import AppKit
import Darwin

struct ProcessGroup {
    var name: String
    /// Sum of physical footprints, the number Activity Monitor shows in its Memory column.
    var footprint: UInt64
    var count: Int
    var iconPath: String?
    /// For agents, one entry per session, named after its project folder.
    var sessions: [ProcessGroup] = []
    /// The heaviest thing inside a session, when it stands out.
    var detail: String?
}

/// Groups processes as people think of them: an app with its helpers, an agent with all it spawned, a typed command.
enum Processes {
    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "tcsh", "csh", "nu", "login", "tmux", "screen", "sshd", "sshd-session", "sudo"]
    private static let terminals: Set<String> = ["ghostty", "terminal", "iterm", "iterm2", "wezterm", "kitty", "alacritty", "warp", "hyper", "tabby", "rio"]
    private static let knownCommands: [String: String] = [
        "launchd_sim": "Simulator", "mds": "Spotlight", "mds_stores": "Spotlight", "mdworker_shared": "Spotlight",
        "com.apple.Virtualization.VirtualMachine": "Virtual Machines",
    ]
    private static let runtimes: [String: String] = [
        "node": "Node.js", "bun": "Bun", "deno": "Deno", "python": "Python", "python3": "Python",
        "ruby": "Ruby", "java": "Java", "php": "PHP", "perl": "Perl",
    ]

    private struct Info {
        var ppid: pid_t
        var name: String
        var path: String?
        var footprint: UInt64?
    }

    private enum Key: Hashable {
        case app(String)
        case agent(String)
        case command(String)
    }

    static func topGroups(_ limit: Int) -> [ProcessGroup] {
        let infos = snapshot()
        // Display names come from Info.plist, which is slow to read, so only the groups shown get one.
        func bundle(of path: String?) -> (path: String, name: String, isTerminal: Bool)? {
            guard let path, let range = path.range(of: ".app/") else { return nil }
            let bundlePath = String(path[..<range.lowerBound]) + ".app"
            let fileName = String(bundlePath.split(separator: "/").last?.dropLast(4) ?? "")
            return (bundlePath, fileName, terminals.contains(fileName.lowercased()))
        }
        let responsible = responsiblePID()

        // What a process inherits from its ancestors, memoized because siblings share long chains.
        enum Lineage {
            case agent(String, session: pid_t)
            case app(path: String, name: String)
            case terminal
            case root(pid_t)
        }
        var lineages: [pid_t: Lineage] = [:]
        func lineage(of pid: pid_t, depth: Int = 0) -> Lineage {
            if let cached = lineages[pid] { return cached }
            guard let info = infos[pid] else { return .root(pid) }
            let result: Lineage
            if let agent = agentName(info) {
                // Subagents belong to the session of the outermost agent above them.
                var session = pid
                if info.ppid > 1, info.ppid != pid, depth < 64, case .agent(agent, let parentSession) = lineage(of: info.ppid, depth: depth + 1) {
                    session = parentSession
                }
                result = .agent(agent, session: session)
            } else if let app = bundle(of: info.path) {
                result = app.isTerminal ? .terminal : .app(path: app.path, name: app.name)
            } else if info.ppid <= 1 || info.ppid == pid || depth > 64 || infos[info.ppid] == nil {
                result = .root(pid)
            } else {
                // A shell passes on its agent or app, but starts a new command root.
                let parentIsShell = shells.contains(infos[info.ppid]?.name.trimmingCharacters(in: ["-"]) ?? "")
                switch lineage(of: info.ppid, depth: depth + 1) {
                case .agent(let name, let session): result = .agent(name, session: session)
                case .app(let path, let name): result = .app(path: path, name: name)
                case .terminal: result = .root(pid)
                case .root(let root): result = .root(parentIsShell ? pid : root)
                }
            }
            lineages[pid] = result
            return result
        }

        var commandNames: [pid_t: String] = [:]
        func key(for pid: pid_t) -> (Key, String, String?) {
            if let app = bundle(of: infos[pid]?.path) { return (.app(app.path), app.name, app.path) }
            switch lineage(of: pid) {
            case .agent(let name, _): return (.agent(name), name, nil)
            case .app(let path, let name): return (.app(path), name, path)
            case .terminal, .root:
                break
            }
            if let responsible, case let owner = responsible(pid), owner > 0, owner != pid,
               let app = bundle(of: infos[owner]?.path ?? path(of: owner)), !app.isTerminal {
                return (.app(app.path), app.name, app.path)
            }
            guard case .root(let root) = lineage(of: pid) else { return (.command("?"), "?", nil) }
            let name = commandNames[root] ?? commandName(root, info: infos[root])
            commandNames[root] = name
            return (.command(name), name, infos[root]?.path)
        }

        struct Session {
            var footprint: UInt64 = 0
            var count = 0
            var heaviest: (pid: pid_t, footprint: UInt64)?
        }
        var groups: [Key: ProcessGroup] = [:]
        var sessions: [Key: [pid_t: Session]] = [:]
        for (pid, info) in infos {
            guard let footprint = info.footprint, footprint > 0 else { continue }
            let (key, name, icon) = key(for: pid)
            groups[key, default: ProcessGroup(name: name, footprint: 0, count: 0, iconPath: icon)].footprint += footprint
            groups[key]?.count += 1
            if case .agent = key, case .agent(_, let root) = lineage(of: pid) {
                var session = sessions[key, default: [:]][root, default: Session()]
                session.footprint += footprint
                session.count += 1
                if agentName(info) == nil, footprint > session.heaviest?.footprint ?? 0 { session.heaviest = (pid, footprint) }
                sessions[key, default: [:]][root] = session
            }
        }

        return groups.sorted { $0.value.footprint > $1.value.footprint }.prefix(limit).map { key, group in
            var group = group
            if let bundlePath = group.iconPath, bundlePath.hasSuffix(".app"), let info = Bundle(path: bundlePath)?.infoDictionary {
                group.name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? group.name
            }
            group.sessions = (sessions[key] ?? [:]).sorted { $0.value.footprint > $1.value.footprint }.map { root, session in
                var detail: String?
                // Named only when it's a sizable share, like a model running inside the session.
                if let heaviest = session.heaviest, heaviest.footprint > 200_000_000, heaviest.footprint * 4 > session.footprint {
                    detail = commandName(heaviest.pid, info: infos[heaviest.pid])
                }
                return ProcessGroup(name: projectName(of: root), footprint: session.footprint, count: session.count, iconPath: nil, detail: detail)
            }
            return group
        }
    }

    private static func projectName(of pid: pid_t) -> String {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return "pid \(pid)" }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { string(from: $0) }
        if path == NSHomeDirectory() { return "~" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func agentName(_ info: Info) -> String? {
        if info.name == "claude" || info.path?.contains("/claude/versions/") == true { return "Claude Code" }
        if info.name == "codex" { return "Codex" }
        return nil
    }

    /// Runtimes are named after the script they run, e.g. "wrangler (Node.js)".
    private static func commandName(_ pid: pid_t, info: Info?) -> String {
        let name = info?.name ?? "pid \(pid)"
        if let known = knownCommands[name] { return known }
        let base = name.lowercased().split(separator: ".").first.map(String.init) ?? name
        guard let runtime = runtimes[base] ?? runtimes[base.trimmingCharacters(in: .decimalDigits.union(["."]))] else { return name }
        guard let script = arguments(of: pid).dropFirst().first(where: { !$0.hasPrefix("-") }) else { return runtime }
        return "\(scriptName(script)) (\(runtime))"
    }

    private static func scriptName(_ script: String) -> String {
        if let range = script.range(of: "/node_modules/", options: .backwards) {
            let parts = script[range.upperBound...].split(separator: "/")
            if parts.first == ".bin", parts.count > 1 { return String(parts[1]) }
            if let first = parts.first, first.hasPrefix("@"), parts.count > 1 { return "\(first)/\(parts[1])" }
            if let first = parts.first { return String(first) }
        }
        let last = script.split(separator: "/").last.map(String.init) ?? script
        return last.split(separator: ".").first.map(String.init) ?? last
    }

    private static func snapshot() -> [pid_t: Info] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let found = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard found > 0 else { return [:] }

        var infos: [pid_t: Info] = [:]
        infos.reserveCapacity(Int(found))
        var bsd = proc_bsdinfo()
        var usage = rusage_info_v4()
        for pid in pids.prefix(Int(found)) where pid > 0 {
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { continue }
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            let name = withUnsafeBytes(of: bsd.pbi_name) { string(from: $0) }
            let comm = withUnsafeBytes(of: bsd.pbi_comm) { string(from: $0) }
            infos[pid] = Info(
                ppid: pid_t(bsd.pbi_ppid),
                name: name.isEmpty ? comm : name,
                path: path(of: pid),
                footprint: status == 0 ? usage.ri_phys_footprint : nil
            )
        }
        return infos
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBytes { string(from: $0) }
    }

    private static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        // Layout: argc, executable path, NUL padding, then argc NUL-terminated arguments.
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < Int(argc), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }

    private static func string(from bytes: UnsafeRawBufferPointer) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t

    /// The process macOS charges a helper to, e.g. Safari for its web content; private, but Activity Monitor uses it.
    private static func responsiblePID() -> ResponsibleFunction? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }

    static func icon(for group: ProcessGroup) -> NSImage {
        let path: String? = switch group.name {
        case "Claude Code": NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")?.path ?? group.iconPath
        case "Codex": NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat")?.path ?? group.iconPath
        case "Simulator": (NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iphonesimulator")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode"))?.path ?? group.iconPath
        default: group.iconPath
        }
        let icon = NSWorkspace.shared.icon(forFile: path ?? "/bin/sh")
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
