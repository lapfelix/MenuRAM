import AppKit

enum DropdownAction {
    case openActivityMonitor
    case toggleGroup(String)
    case toggleLaunchAtLogin
    case setInterval(TimeInterval)
    case quit
}

enum DropdownRow {
    case info(NSAttributedString)
    case header(String)
    case process(ProcessRow)
    case separator
    case intervals(options: [TimeInterval], selected: TimeInterval)
    case action(String, checked: Bool, shortcut: String?, DropdownAction)

    var height: CGFloat {
        switch self {
        case .separator: 11
        case .header: 22
        default: 24
        }
    }

    var action: DropdownAction? {
        switch self {
        case .process(let row): row.expansion.map { _ in .toggleGroup(row.name) } ?? .openActivityMonitor
        case .info: .openActivityMonitor
        case .action(_, _, _, let action): action
        case .header, .separator, .intervals: nil
        }
    }
}

struct ProcessRow {
    var icon: NSImage?
    var name: String
    var detail: String?
    var count: Int
    var size: String
    /// nil when the row can't expand; otherwise whether it is expanded.
    var expansion: Bool?
}

/// A menu look-alike: a real NSMenu leaves ~7 MB of heap behind after it first opens; this is freed on close.
@MainActor
final class Dropdown: NSObject {
    private let panel: DropdownPanel
    private let view: DropdownView
    private var monitor: Any?
    private var activationObserver: NSObjectProtocol?
    var onClose: (() -> Void)?

    init(rows: [DropdownRow], perform: @escaping (DropdownAction) -> Void) {
        view = DropdownView(rows: rows)
        panel = DropdownPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        view.perform = { [weak self] action in
            if case .toggleGroup = action {} else { self?.close() }
            perform(action)
        }
        view.cancel = { [weak self] in self?.close() }

        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        background.maskImage = Self.mask(radius: 10)
        background.addSubview(view)
        view.frame = background.bounds
        view.autoresizingMask = [.width, .height]

        panel.contentView = background
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .moveToActiveSpace]
    }

    func show(below button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = view.fittingSize
        var origin = NSPoint(x: anchor.minX - 6, y: buttonWindow.frame.minY - 4 - size.height)
        if let screen = buttonWindow.screen?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 6), screen.maxX - size.width - 6)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        // Close on outside clicks and app switches, not on key loss, which background apps cause constantly.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.close() }
        }
    }

    func update(rows: [DropdownRow]) {
        view.rows = rows
        let size = view.fittingSize
        if size != panel.frame.size {
            let top = panel.frame.maxY
            panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
        }
    }

    func close() {
        guard panel.isVisible else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        monitor = nil
        activationObserver = nil
        panel.orderOut(nil)
        onClose?()
    }

    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

private final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class DropdownView: NSView {
    private static let width: CGFloat = 320
    private static let padding: CGFloat = 5
    private static let inset: CGFloat = 14
    private static let font = NSFont.menuFont(ofSize: 0)
    private static let headerFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    private static let digitFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    var rows: [DropdownRow] {
        didSet {
            if let hovered, hovered >= rows.count { self.hovered = nil }
            needsDisplay = true
        }
    }
    var perform: ((DropdownAction) -> Void)?
    var cancel: (() -> Void)?
    private var hovered: Int?
    private var hoveredSegment: Int?

    init(rows: [DropdownRow]) {
        self.rows = rows
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var fittingSize: NSSize {
        NSSize(width: Self.width, height: rows.reduce(Self.padding * 2) { $0 + $1.height })
    }

    private func rect(of index: Int) -> NSRect {
        var y = Self.padding
        for row in rows[..<index] { y += row.height }
        return NSRect(x: 0, y: y, width: bounds.width, height: rows[index].height)
    }

    private func index(at point: NSPoint) -> Int? {
        var y = Self.padding
        for (index, row) in rows.enumerated() {
            if point.y >= y, point.y < y + row.height { return index }
            y += row.height
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, row) in rows.enumerated() {
            let rowRect = rect(of: index)
            guard rowRect.intersects(dirtyRect) else { continue }
            let highlighted = index == hovered && row.action != nil
            if highlighted {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: rowRect.insetBy(dx: Self.padding, dy: 0), xRadius: 5, yRadius: 5).fill()
            }
            let primary: NSColor = highlighted ? .white : .labelColor
            let secondary: NSColor = highlighted ? .white.withAlphaComponent(0.8) : .secondaryLabelColor
            let content = rowRect.insetBy(dx: Self.inset, dy: 0)

            switch row {
            case .info(let text):
                let title = NSMutableAttributedString(attributedString: text)
                if highlighted { title.addAttribute(.foregroundColor, value: NSColor.white, range: NSRange(location: 0, length: title.length)) }
                drawText(title, in: content)
            case .header(let text):
                drawText(text, font: Self.headerFont, color: .secondaryLabelColor, in: content)
            case .process(let row):
                let sizeWidth = drawText(row.size, font: Self.digitFont, color: secondary, in: content, alignRight: true)
                row.icon?.draw(in: NSRect(x: content.minX, y: content.midY - 8, width: 16, height: 16), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                var nameRect = content
                nameRect.origin.x += 22
                nameRect.size.width -= 22 + sizeWidth + 12
                // The name truncates first so the detail or count stays visible.
                let suffix: NSAttributedString? = if let detail = row.detail {
                    NSAttributedString(string: "  \(detail)", attributes: [.font: Self.font, .foregroundColor: secondary])
                } else if row.count > 1 {
                    NSAttributedString(string: "  \(row.count)", attributes: [.font: Self.digitFont, .foregroundColor: secondary])
                } else {
                    nil
                }
                let chevronWidth: CGFloat = row.expansion == nil ? 0 : 16
                let suffixWidth = min(suffix?.size().width ?? 0, nameRect.width / 2)
                var titleRect = nameRect
                titleRect.size.width -= suffixWidth + chevronWidth
                var x = titleRect.minX + drawText(row.name, font: Self.font, color: primary, in: titleRect)
                if let suffix {
                    x += drawText(suffix, in: NSRect(x: x, y: nameRect.minY, width: suffixWidth, height: nameRect.height))
                }
                if let expanded = row.expansion {
                    drawSymbol(expanded ? "chevron.down" : "chevron.right", color: secondary, at: NSPoint(x: x + 6, y: content.midY))
                }
            case .separator:
                NSColor.separatorColor.setFill()
                NSRect(x: content.minX, y: rowRect.midY.rounded(.down), width: content.width, height: 1).fill()
            case .intervals(let options, let selected):
                drawText("Update Every", font: Self.font, color: .labelColor, in: content)
                for (segment, frame) in segmentFrames(options: options, in: rowRect).enumerated() {
                    let isSelected = options[segment] == selected
                    if isSelected || segment == hoveredSegment && index == hovered {
                        (isSelected ? NSColor.controlAccentColor : NSColor.quaternaryLabelColor).setFill()
                        NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5).fill()
                    }
                    let label = Self.label(for: options[segment])
                    let size = label.size(withAttributes: [.font: Self.font])
                    label.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2), withAttributes: [
                        .font: Self.font,
                        .foregroundColor: isSelected ? NSColor.white : NSColor.labelColor,
                    ])
                }
            case .action(let title, let checked, let shortcut, _):
                var trailing: CGFloat = 0
                if let shortcut {
                    trailing = drawText(shortcut, font: Self.font, color: secondary, in: content, alignRight: true) + 8
                }
                if checked {
                    drawSymbol("checkmark", color: primary, at: NSPoint(x: content.maxX - trailing - 12, y: content.midY))
                }
                drawText(title, font: Self.font, color: primary, in: content)
            }
        }
    }

    /// Draws an SF Symbol tinted with `color`, its leading edge at `point.x`, centered on `point.y`.
    private func drawSymbol(_ name: String, color: NSColor, at point: NSPoint) {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) else { return }
        let tinted = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: point.x, y: point.y - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    @discardableResult
    private func drawText(_ string: String, font: NSFont, color: NSColor, in rect: NSRect, alignRight: Bool = false) -> CGFloat {
        drawText(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]), in: rect, alignRight: alignRight)
    }

    @discardableResult
    private func drawText(_ text: NSAttributedString, in rect: NSRect, alignRight: Bool = false) -> CGFloat {
        let size = text.size()
        let width = min(size.width, rect.width)
        let x = alignRight ? rect.maxX - width : rect.minX
        let frame = NSRect(x: x, y: rect.midY - size.height / 2, width: width, height: size.height)
        text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        return width
    }

    private static func label(for interval: TimeInterval) -> String {
        interval < 1 ? "\(interval)s" : "\(Int(interval))s"
    }

    private func segmentFrames(options: [TimeInterval], in rowRect: NSRect) -> [NSRect] {
        var x = rowRect.maxX - Self.inset + 6
        var frames: [NSRect] = []
        for option in options.reversed() {
            let width = Self.label(for: option).size(withAttributes: [.font: Self.font]).width + 12
            x -= width
            frames.append(NSRect(x: x, y: rowRect.midY - 9, width: width, height: 18))
            x -= 2
        }
        return frames.reversed()
    }

    private func updateHover(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = bounds.contains(point) ? index(at: point) : nil
        var segment: Int?
        if let index, case .intervals(let options, _) = rows[index] {
            segment = segmentFrames(options: options, in: rect(of: index)).firstIndex { $0.contains(point) }
        }
        if index != hovered || segment != hoveredSegment {
            hovered = index
            hoveredSegment = segment
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseDragged(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) {
        hovered = nil
        hoveredSegment = nil
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        updateHover(event)
        guard let hovered else { return }
        if case .intervals(let options, _) = rows[hovered] {
            if let hoveredSegment { perform?(.setInterval(options[hoveredSegment])) }
        } else if let action = rows[hovered].action {
            perform?(action)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancel?() // escape
        case 125: moveHover(by: 1) // down
        case 126: moveHover(by: -1) // up
        case 123, 124:
            if let hovered, case .process(let row) = rows[hovered], let expanded = row.expansion {
                if expanded != (event.keyCode == 124) { perform?(.toggleGroup(row.name)) }
            } else {
                moveSegment(by: event.keyCode == 124 ? 1 : -1)
            }
        case 36, 76, 49: // return, enter, space
            if let hovered, let action = rows[hovered].action { perform?(action) }
            else if let hovered, case .intervals(let options, _) = rows[hovered], let hoveredSegment { perform?(.setInterval(options[hoveredSegment])) }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "q" {
            perform?(.quit)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func isSelectable(_ row: DropdownRow) -> Bool {
        if case .intervals = row { return true }
        return row.action != nil
    }

    private func moveHover(by step: Int) {
        var index = hovered ?? (step > 0 ? -1 : rows.count)
        repeat { index += step } while rows.indices.contains(index) && !isSelectable(rows[index])
        guard rows.indices.contains(index) else { return }
        hovered = index
        hoveredSegment = nil
        if case .intervals(let options, let selected) = rows[index] { hoveredSegment = options.firstIndex(of: selected) }
        needsDisplay = true
    }

    private func moveSegment(by step: Int) {
        guard let hovered, case .intervals(let options, _) = rows[hovered] else { return }
        hoveredSegment = min(max((hoveredSegment ?? 0) + step, 0), options.count - 1)
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menu }

    override func accessibilityChildren() -> [Any]? {
        rows.indices.compactMap { index -> Any? in
            let row = rows[index]
            let label: String
            switch row {
            case .info(let text): label = text.string
            case .process(let row): label = [row.name, row.detail, row.count > 1 ? "\(row.count) processes" : nil, row.size, row.expansion.map { $0 ? "expanded" : "collapsed" }].compactMap { $0 }.joined(separator: ", ")
            case .action(let title, let checked, _, _): label = checked ? "\(title), on" : title
            case .header(let text): label = text
            case .intervals(_, let selected): label = "Update every \(Self.label(for: selected))"
            case .separator: return nil
            }
            let element = RowElement(label: label, frame: NSAccessibility.screenRect(fromView: self, rect: rect(of: index)), parent: self)
            if let action = row.action { element.press = { [weak self] in self?.perform?(action) } }
            return element
        }
    }
}

private final class RowElement: NSAccessibilityElement {
    var press: (() -> Void)?

    init(label: String, frame: NSRect, parent: Any) {
        super.init()
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(label)
        setAccessibilityFrame(frame)
        setAccessibilityParent(parent)
    }

    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }
}
