import AppKit

/// Synthetic data for screenshots (`--demo`): climbs from normal through warning to critical.
@MainActor
final class Demo {
    let enabled: Bool
    private var step = 0

    init(enabled: Bool) { self.enabled = enabled }

    func next() -> MemorySample {
        defer { step += 1 }
        let t = Double(step % 60)
        let base = t < 18 ? 22.0 : t < 34 ? 22 + (t - 18) * 2.6 : 64 + (t - 34) * 0.9
        let pressure = UInt8(min(max(base + sin(t * 1.3) * 1.2, 0), 100))
        let level: PressureLevel = t >= 46 ? .critical : t >= 26 ? .warning : .normal
        return MemorySample(pressure: pressure, level: level)
    }

    let groups: [ProcessGroup] = [
        ProcessGroup(name: "Xcode", footprint: 9_100_000_000, count: 12, iconPath: nil),
        ProcessGroup(name: "Claude Code", footprint: 6_800_000_000, count: 19, iconPath: nil, sessions: [
            ProcessGroup(name: "tts-research", footprint: 3_900_000_000, count: 6, iconPath: nil, detail: "speech"),
            ProcessGroup(name: "ios-app", footprint: 1_700_000_000, count: 7, iconPath: nil, detail: "firebase (Node.js)"),
            ProcessGroup(name: "MenuRAM", footprint: 700_000_000, count: 4, iconPath: nil),
            ProcessGroup(name: "website", footprint: 500_000_000, count: 2, iconPath: nil),
        ]),
        ProcessGroup(name: "Safari", footprint: 3_900_000_000, count: 23, iconPath: nil),
        ProcessGroup(name: "Simulator", footprint: 2_400_000_000, count: 214, iconPath: nil),
        ProcessGroup(name: "Finder", footprint: 410_000_000, count: 1, iconPath: nil),
    ]

    func icon(for group: ProcessGroup) -> NSImage {
        let ids = ["Xcode": "com.apple.dt.Xcode", "Claude Code": "com.anthropic.claudefordesktop", "Safari": "com.apple.Safari", "Simulator": "com.apple.iphonesimulator", "Finder": "com.apple.finder"]
        guard ids[group.name].flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }) != nil else { return Processes.icon(for: group) }
        let icon = NSWorkspace.shared.icon(forFile: NSWorkspace.shared.urlForApplication(withBundleIdentifier: ids[group.name] ?? "")?.path ?? "")
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
