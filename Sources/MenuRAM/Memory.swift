import Darwin
import Foundation

enum PressureLevel: UInt8 {
    case normal = 1
    case warning = 2
    case critical = 4

    var name: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

struct MemorySample {
    /// 0–100, the value Activity Monitor plots as "Memory Pressure".
    var pressure: UInt8
    var level: PressureLevel
}

/// MIBs are resolved once so each sample is two allocation-free sysctl calls.
struct MemorySampler {
    private let freeLevelMIB = resolveMIB("kern.memorystatus_level")
    private let pressureLevelMIB = resolveMIB("kern.memorystatus_vm_pressure_level")

    func sample() -> MemorySample {
        let free = min(max(readInt32(freeLevelMIB), 0), 100)
        let level = PressureLevel(rawValue: UInt8(clamping: readInt32(pressureLevelMIB))) ?? .normal
        return MemorySample(pressure: UInt8(100 - free), level: level)
    }
}

private func resolveMIB(_ name: String) -> [Int32] {
    var mib = [Int32](repeating: 0, count: Int(CTL_MAXNAME))
    var length = mib.count
    guard sysctlnametomib(name, &mib, &length) == 0 else { return [] }
    return Array(mib.prefix(length))
}

private func readInt32(_ mib: [Int32]) -> Int32 {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    let result = mib.withUnsafeBufferPointer { buffer in
        sysctl(UnsafeMutablePointer(mutating: buffer.baseAddress), UInt32(buffer.count), &value, &size, nil, 0)
    }
    return result == 0 ? value : 0
}

struct MemoryStats {
    var used: UInt64
    var total: UInt64
    var swapUsed: UInt64

    /// Same breakdown as Activity Monitor: used = app memory + wired + compressed.
    static func current() -> MemoryStats {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = UInt64(getpagesize())
        var used: UInt64 = 0
        if result == KERN_SUCCESS {
            let app = UInt64(info.internal_page_count) - min(UInt64(info.internal_page_count), UInt64(info.purgeable_count))
            used = (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * page
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0

        return MemoryStats(used: used, total: ProcessInfo.processInfo.physicalMemory, swapUsed: swapUsed)
    }
}
