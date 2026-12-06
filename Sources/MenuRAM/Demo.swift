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

    let names = ["Xcode", "Safari", "Music", "Mail", "Finder"]
    let processes = [6.4, 3.1, 2.2, 0.9, 0.4].map {
        ProcessMemory(pid: 0, footprint: UInt64($0 * 1_073_741_824))
    }

    func icon(_ index: Int) -> NSImage {
        let ids = ["com.apple.dt.Xcode", "com.apple.Safari", "com.apple.Music", "com.apple.mail", "com.apple.finder"]
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ids[index]) else { return NSImage() }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
