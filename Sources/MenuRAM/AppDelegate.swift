import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let intervals: [TimeInterval] = [0.5, 1, 2, 5, 10]
    private static let intervalKey = "UpdateInterval"
    private static let processCount = 5

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let sampler = MemorySampler()
    private let demo = Demo(enabled: CommandLine.arguments.contains("--demo"))
    private var history = History(capacity: Graph.historyCapacity)
    private var timer: DispatchSourceTimer?
    private var pressureSource: DispatchSourceMemoryPressure?

    private let menu = NSMenu()
    private let summaryItem = NSMenuItem()
    private let usageItem = NSMenuItem()
    private var processItems: [NSMenuItem] = []
    private let intervalMenu = NSMenu()
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    private var menuIsOpen = false

    private var interval: TimeInterval {
        get {
            let stored = UserDefaults.standard.double(forKey: Self.intervalKey)
            return Self.intervals.contains(stored) ? stored : 10
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.intervalKey) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        statusItem.menu = menu
        // Seed a full flat history so the graph isn't an empty box at launch.
        let first = demo.enabled ? nil : sampler.sample()
        for _ in 0..<history.capacity - 1 { history.append(first ?? demo.next()) }
        tick()
        startTimer()
        observePressureChanges()
        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [statusItem] in
                statusItem.button?.performClick(nil)
            }
        }
    }

    private func startTimer() {
        timer?.cancel()
        // The main queue is serviced while the menu tracks, so the graph keeps moving.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(Int(interval * 100)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.resume()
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
        if menuIsOpen { refreshMenuContents() }
    }

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        // Enabled so the level color isn't dimmed; clicking opens Activity Monitor.
        for item in [summaryItem, usageItem] {
            item.action = #selector(openActivityMonitor)
            item.target = self
        }
        menu.addItem(summaryItem)
        menu.addItem(usageItem)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Top Memory", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for _ in 0..<Self.processCount {
            let item = NSMenuItem(title: "", action: #selector(openActivityMonitor), keyEquivalent: "")
            item.target = self
            processItems.append(item)
            menu.addItem(item)
        }
        menu.addItem(.separator())

        for value in Self.intervals {
            let title = value < 1 ? "\(value) Seconds" : "\(Int(value)) Second\(value == 1 ? "" : "s")"
            let item = NSMenuItem(title: title, action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            intervalMenu.addItem(item)
        }
        let intervalItem = NSMenuItem(title: "Update Every", action: nil, keyEquivalent: "")
        intervalItem.submenu = intervalMenu
        menu.addItem(intervalItem)

        loginItem.target = self
        menu.addItem(loginItem)

        let activityMonitor = NSMenuItem(title: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        activityMonitor.target = self
        menu.addItem(activityMonitor)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit MenuRAM", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        refreshMenuContents()
        for item in intervalMenu.items {
            item.state = (item.representedObject as? TimeInterval) == interval ? .on : .off
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }

    private func refreshMenuContents() {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory

        if let sample = history.last {
            let title = NSMutableAttributedString(string: "Memory Pressure  \(sample.pressure)%  ", attributes: [.font: NSFont.menuFont(ofSize: 0)])
            let levelColor: NSColor = switch sample.level {
            case .normal: .secondaryLabelColor
            case .warning: .systemOrange
            case .critical: .systemRed
            }
            title.append(NSAttributedString(string: sample.level.name, attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: levelColor,
            ]))
            summaryItem.attributedTitle = title
        }

        let stats = MemoryStats.current()
        usageItem.title = "\(formatter.string(fromByteCount: Int64(stats.used))) of \(formatter.string(fromByteCount: Int64(stats.total))) used · Swap \(formatter.string(fromByteCount: Int64(stats.swapUsed)))"

        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 250)]
        let font = NSFont.menuFont(ofSize: 0)
        let processes = demo.enabled ? demo.processes : Processes.top(Self.processCount)
        for (index, item) in processItems.enumerated() {
            guard index < processes.count else {
                item.isHidden = true
                continue
            }
            let process = processes[index]
            let path = Processes.path(of: process.pid)
            let name = demo.enabled ? demo.names[index] : Processes.name(of: process.pid, path: path)
            let title = NSMutableAttributedString(string: "\(name)\t", attributes: [.font: font, .paragraphStyle: paragraph])
            title.append(NSAttributedString(string: formatter.string(fromByteCount: Int64(process.footprint)), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
            item.attributedTitle = title
            let icon = demo.enabled ? demo.icon(index) : Processes.icon(of: process.pid, path: path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.isHidden = false
        }
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? TimeInterval else { return }
        interval = value
        startTimer()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
}
