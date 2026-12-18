import Darwin
import Foundation
import MuseProtocol
import SystemConfiguration

/// Local computer name. Dynamic store, then local host name, then gethostname(2).
/// Empty results are skipped. This path does not resolve DNS.
public func localMachineName() -> String {
    if let name = dynamicStoreString(SCDynamicStoreCopyComputerName(nil, nil)) { return name }
    if let name = dynamicStoreString(SCDynamicStoreCopyLocalHostName(nil)) { return name }
    if let name = posixHostName() { return name }
    return "Mac"
}

private func dynamicStoreString(_ value: CFString?) -> String? {
    guard let value else { return nil }
    let trimmed = (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func posixHostName() -> String? {
    var buffer = [CChar](repeating: 0, count: 256)
    guard gethostname(&buffer, buffer.count) == 0 else { return nil }
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    let trimmed = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

public func deviceHealth(version: String = museMacControlVersion) -> [String: JSONValue] {
    var health: [String: JSONValue] = [
        "version": .string(version),
        "hostname": .string(localMachineName()),
    ]
    if let uptime = systemUptime() {
        health["uptime_s"] = .int(uptime)
    }
    if let load = loadAverages() {
        health["load"] = .array(load.map { .double($0) })
    }
    if let memory = memoryMegabytes() {
        health["memory_mb"] = .object([
            "total": .int(memory.total),
            "available": .int(memory.available),
        ])
    }
    if let disk = diskGigabytes() {
        health["disk_gb"] = .object([
            "total": .double(disk.total),
            "free": .double(disk.free),
        ])
    }
    if let cpu = cpuTicks() {
        health["cpu"] = .object([
            "user": .int(Int(cpu.user)),
            "system": .int(Int(cpu.system)),
            "idle": .int(Int(cpu.idle)),
            "nice": .int(Int(cpu.nice)),
        ])
    }
    let model = hardwareModel()
    if model != "mac" {
        health["model"] = .string(model)
    }
    health["telemetry"] = .object(CommandTelemetry.shared.summaryJSON())
    return health
}

func hardwareModel() -> String {
    sysctlString("hw.model") ?? "mac"
}

private func systemUptime() -> Int? {
    var boot = timeval()
    var size = MemoryLayout<timeval>.stride
    guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return nil }
    let booted = Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000
    let uptime = Date().timeIntervalSince1970 - booted
    guard uptime >= 0 else { return nil }
    return Int(uptime)
}

private struct VMLoadAverage {
    var load1: UInt32
    var load5: UInt32
    var load15: UInt32
    var scale: Int
}

private func loadAverages() -> [Double]? {
    guard MemoryLayout<VMLoadAverage>.stride == 24 else { return nil }
    var average = VMLoadAverage(load1: 0, load5: 0, load15: 0, scale: 0)
    var size = MemoryLayout<VMLoadAverage>.stride
    guard sysctlbyname("vm.loadavg", &average, &size, nil, 0) == 0, average.scale > 0 else { return nil }
    let scale = Double(average.scale)
    return [average.load1, average.load5, average.load15].map { value in
        (Double(value) / scale * 100).rounded() / 100
    }
}

private func memoryMegabytes() -> (total: Int, available: Int)? {
    guard let totalBytes = sysctlUInt64("hw.memsize"), totalBytes > 0 else { return nil }
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &stats) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
        }
    }
    guard result == KERN_SUCCESS else {
        return (Int(totalBytes / (1024 * 1024)), 0)
    }
    var page: vm_size_t = 0
    guard host_page_size(mach_host_self(), &page) == KERN_SUCCESS, page > 0 else {
        return (Int(totalBytes / (1024 * 1024)), 0)
    }
    let pageBytes = UInt64(page)
    let availablePages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.speculative_count)
    let available = availablePages * pageBytes
    return (Int(totalBytes / (1024 * 1024)), Int(available / (1024 * 1024)))
}

private func cpuTicks() -> (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            host_statistics64(mach_host_self(), HOST_CPU_LOAD_INFO, rebound, &count)
        }
    }
    guard result == KERN_SUCCESS else { return nil }
    return (
        user: UInt32(info.cpu_ticks.0),
        system: UInt32(info.cpu_ticks.1),
        idle: UInt32(info.cpu_ticks.2),
        nice: UInt32(info.cpu_ticks.3)
    )
}

private func diskGigabytes() -> (total: Double, free: Double)? {
    let attributes: [FileAttributeKey: Any]
    do {
        attributes = try FileManager.default.attributesOfFileSystem(forPath: "/")
    } catch {
        return statfsGigabytes()
    }
    guard let total = (attributes[.systemSize] as? NSNumber)?.doubleValue,
          let free = (attributes[.systemFreeSize] as? NSNumber)?.doubleValue else {
        return statfsGigabytes()
    }
    return (gigabytes(total), gigabytes(free))
}

private func statfsGigabytes() -> (total: Double, free: Double)? {
    var stats = Darwin.statfs()
    guard statfs("/", &stats) == 0 else { return nil }
    let block = Double(stats.f_bsize)
    return (gigabytes(block * Double(stats.f_blocks)), gigabytes(block * Double(stats.f_bavail)))
}

private func gigabytes(_ bytes: Double) -> Double {
    (bytes / 1_000_000_000 * 10).rounded() / 10
}

private func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    let text = String(decoding: bytes, as: UTF8.self)
    return text.isEmpty ? nil : text
}

private func sysctlUInt64(_ name: String) -> UInt64? {
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    return value
}
