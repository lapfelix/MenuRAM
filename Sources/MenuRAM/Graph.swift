import AppKit

/// Fixed-size ring buffer of samples; no allocation after init.
struct History {
    let capacity: Int
    private var pressures: [UInt8]
    private var levels: [PressureLevel]
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = capacity
        pressures = [UInt8](repeating: 0, count: capacity)
        levels = [PressureLevel](repeating: .normal, count: capacity)
    }

    mutating func append(_ sample: MemorySample) {
        pressures[head] = sample.pressure
        levels[head] = sample.level
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    /// Index 0 is the oldest sample.
    subscript(index: Int) -> MemorySample {
        let slot = (head - count + index + capacity) % capacity
        return MemorySample(pressure: pressures[slot], level: levels[slot])
    }

    var last: MemorySample? { count > 0 ? self[count - 1] : nil }

    var isAllNormal: Bool {
        (0..<count).allSatisfy { self[$0].level == .normal }
    }
}

enum Graph {
    static let size = NSSize(width: 20, height: 16)
    static let historyCapacity = 37

    /// All-normal history is a template image so the menu bar tints it; yellow and red need color.
    static func image(for history: History) -> NSImage {
        let template = history.isAllNormal
        let image = NSImage(size: size, flipped: false) { bounds in
            draw(history, in: bounds, template: template)
            return true
        }
        image.isTemplate = template
        return image
    }

    private static func draw(_ history: History, in bounds: NSRect, template: Bool) {
        let foreground: NSColor = template ? .black : .labelColor
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        let border = NSBezierPath(roundedRect: frame, xRadius: 4, yRadius: 4)

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5).addClip()
        drawSamples(history, in: frame.insetBy(dx: 0.5, dy: 0.5), foreground: foreground)
        NSGraphicsContext.restoreGraphicsState()

        foreground.withAlphaComponent(0.5).setStroke()
        border.lineWidth = 1
        border.stroke()
    }

    private static func drawSamples(_ history: History, in area: NSRect, foreground: NSColor) {
        let count = history.count
        guard count > 0 else { return }
        let step = area.width / CGFloat(history.capacity - 1)
        func point(_ index: Int) -> NSPoint {
            let x = area.maxX - CGFloat(count - 1 - index) * step
            let y = area.minY + CGFloat(history[index].pressure) / 100 * area.height
            return NSPoint(x: x, y: y)
        }

        // One shape per run of equal level, starting at the previous sample so runs meet without a gap.
        var runStart = 0
        while runStart < count {
            let level = history[runStart].level
            var runEnd = runStart
            while runEnd + 1 < count, history[runEnd + 1].level == level { runEnd += 1 }

            let first = max(runStart - 1, 0)
            let start = point(first)
            let line = NSBezierPath()
            // A lone first sample still gets a one-step-wide sliver.
            line.move(to: first == runEnd ? NSPoint(x: start.x - step, y: start.y) : start)
            for index in first...runEnd where index > first || first == runEnd {
                line.line(to: point(index))
            }

            let fill = line.copy() as! NSBezierPath
            fill.line(to: NSPoint(x: area.maxX - CGFloat(count - 1 - runEnd) * step, y: area.minY - 1))
            fill.line(to: NSPoint(x: first == runEnd ? start.x - step : start.x, y: area.minY - 1))
            fill.close()

            let color = color(for: level, foreground: foreground)
            color.withAlphaComponent(0.55).setFill()
            fill.fill()
            color.setStroke()
            line.lineWidth = 1
            line.lineJoinStyle = .round
            line.stroke()

            runStart = runEnd + 1
        }
    }

    private static func color(for level: PressureLevel, foreground: NSColor) -> NSColor {
        switch level {
        case .normal: foreground
        case .warning: .systemYellow
        case .critical: .systemRed
        }
    }
}
