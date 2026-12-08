import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let intervals: [TimeInterval] = [0.5, 1, 2, 5, 10]
    private static let intervalKey = "UpdateInterval"
    private static let processCount = 5
    private static let sessionCount = 6

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let sampler = MemorySampler()
    private let demo = Demo(enabled: CommandLine.arguments.contains("--demo"))
    private var history = History(capacity: Graph.historyCapacity)
    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var dropdown: Dropdown?
    private var expandedGroups: Set<String> = []
    private var dropdownClosedAt: TimeInterval = 0
    private var pressedLayer: CALayer?

    private var interval: TimeInterval {
        get {
            let stored = UserDefaults.standard.double(forKey: Self.intervalKey)
            return Self.intervals.contains(stored) ? stored : 10
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.intervalKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(toggleDropdown)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        // Seed a full flat history so the graph isn't an empty box at launch.
        let first = demo.enabled ? nil : sampler.sample()
        for _ in 0..<history.capacity - 1 { history.append(first ?? demo.next()) }
        tick()
        startTimer()
        observePressureChanges()
        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.toggleDropdown() }
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Records an extra sample the moment the kernel changes pressure level.
    private func observePressureChanges() {
        guard !demo.enabled else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        source.resume()
        pressureSource = source
    }

    private func tick() {
        let sample = demo.enabled ? demo.next() : sampler.sample()
        history.append(sample)
        guard let button = statusItem.button else { return }
        button.image = Graph.image(for: history)
        button.setAccessibilityLabel("Memory pressure \(sample.pressure)%, \(sample.level.name)")
        dropdown?.update(rows: makeRows())
    }

    @objc private func toggleDropdown() {
        if let dropdown {
            dropdown.close()
            return
        }
        // The icon's click also reaches the panel's outside-click monitor and closes it first; don't reopen.
        guard let button = statusItem.button, ProcessInfo.processInfo.systemUptime - dropdownClosedAt > 0.3 else { return }
        let dropdown = Dropdown(rows: makeRows()) { [weak self] action in self?.perform(action) }
        dropdown.onClose = { [weak self] in
            self?.dropdownClosedAt = ProcessInfo.processInfo.systemUptime
            self?.setPressed(false)
            // Released on the next turn so the panel isn't freed inside its own callbacks.
            DispatchQueue.main.async { self?.dropdown = nil }
        }
        self.dropdown = dropdown
        dropdown.show(below: button)
        setPressed(true)
    }

    /// Status item buttons only get the system's pressed pill for real menus, so draw one.
    private func setPressed(_ pressed: Bool) {
        guard let button = statusItem.button else { return }
        if !pressed {
            pressedLayer?.removeFromSuperlayer()
            pressedLayer = nil
            return
        }
        button.wantsLayer = true
        let pill = CALayer()
        let height = min(button.bounds.height, 24)
        pill.frame = NSRect(x: 0, y: (button.bounds.height - height) / 2, width: button.bounds.width, height: height)
        pill.cornerRadius = height / 2
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            pill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        }
        button.layer?.insertSublayer(pill, at: 0)
        pressedLayer = pill
    }

    private func makeRows() -> [DropdownRow] {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        let font = NSFont.menuFont(ofSize: 0)
        var rows: [DropdownRow] = []

        if let sample = history.last {
            let title = NSMutableAttributedString(string: "Memory Pressure  \(sample.pressure)%  ", attributes: [.font: font, .foregroundColor: NSColor.labelColor])
            let levelColor: NSColor = switch sample.level {
            case .normal: .secondaryLabelColor
            case .warning: .systemOrange
            case .critical: .systemRed
            }
            title.append(NSAttributedString(string: sample.level.name, attributes: [.font: font, .foregroundColor: levelColor]))
            rows.append(.info(title))
        }

        let stats = MemoryStats.current()
        let usage = "\(formatter.string(fromByteCount: Int64(stats.used))) of \(formatter.string(fromByteCount: Int64(stats.total))) used · Swap \(formatter.string(fromByteCount: Int64(stats.swapUsed)))"
        rows.append(.info(NSAttributedString(string: usage, attributes: [.font: font, .foregroundColor: NSColor.labelColor])))
        rows.append(.separator)
        rows.append(.header("Top Memory"))

        let groups = demo.enabled ? demo.groups : Processes.topGroups(Self.processCount)
        rows += Self.groupRows(groups, expanded: expandedGroups, formatter: formatter) { [demo] group in
            demo.enabled ? demo.icon(for: group) : Processes.icon(for: group)
        }

        rows.append(.separator)
        rows.append(.intervals(options: Self.intervals, selected: interval))
        rows.append(.action("Launch at Login", checked: SMAppService.mainApp.status == .enabled, shortcut: nil, .toggleLaunchAtLogin))
        rows.append(.action("Open Activity Monitor", checked: false, shortcut: nil, .openActivityMonitor))
        rows.append(.separator)
        rows.append(.action("Quit MenuRAM", checked: false, shortcut: "⌘Q", .quit))
        return rows
    }

    static func groupRows(_ groups: [ProcessGroup], expanded expandedGroups: Set<String>, formatter: ByteCountFormatter, icon: (ProcessGroup) -> NSImage) -> [DropdownRow] {
        var rows: [DropdownRow] = []
        for group in groups {
            let expandable = group.sessions.count > 1
            let expanded = expandable && expandedGroups.contains(group.name)
            rows.append(.process(ProcessRow(icon: icon(group), name: group.name, count: group.count, size: formatter.string(fromByteCount: Int64(group.footprint)), expansion: expandable ? expanded : nil)))
            guard expanded else { continue }
            for session in group.sessions.prefix(sessionCount) {
                rows.append(.process(ProcessRow(name: session.name, detail: session.detail, count: session.count, size: formatter.string(fromByteCount: Int64(session.footprint)))))
            }
            let rest = group.sessions.dropFirst(sessionCount)
            if !rest.isEmpty {
                let size = rest.reduce(0) { $0 + $1.footprint }
                rows.append(.process(ProcessRow(name: "\(rest.count) more", count: 0, size: formatter.string(fromByteCount: Int64(size)))))
            }
        }
        return rows
    }

    private func perform(_ action: DropdownAction) {
        switch action {
        case .openActivityMonitor:
            let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        case .toggleLaunchAtLogin:
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        case .toggleGroup(let name):
            if expandedGroups.remove(name) == nil { expandedGroups.insert(name) }
            dropdown?.update(rows: makeRows())
        case .setInterval(let value):
            interval = value
            startTimer()
        case .quit:
            NSApp.terminate(nil)
        }
    }
}
