import Foundation
import Darwin
import IOKit

/// Thin, allocation-light wrappers over `sysctlbyname`.
enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        // Sysctl strings conventionally include a terminator, but decoding the
        // bytes actually returned also stays in bounds if a future key does not.
        return String(
            decoding: buffer.prefix(size).prefix(while: { $0 != 0 })
                .map { UInt8(bitPattern: $0) },
            as: UTF8.self)
    }

    /// Integer sysctls come in two widths — `hw.logicalcpu` is 32-bit,
    /// `hw.memsize` 64 — and the kernel reports which through the out-size.
    /// Reading a 32-bit value into the top of a wider buffer only works for
    /// non-negative values by way of zero-initialisation; switching on the
    /// written size makes negative 32-bit values sign-extend correctly and
    /// turns any unexpected width into `nil` instead of garbage.
    static func integer(_ name: String) -> Int? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        switch size {
        case MemoryLayout<Int32>.size:
            return Int(Int32(truncatingIfNeeded: value))
        case MemoryLayout<Int64>.size:
            return Int(value)
        default:
            return nil
        }
    }

    static func uint32(_ name: String) -> UInt32? {
        var value: UInt32 = 0
        var size = MemoryLayout<UInt32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    static func value<T>(_ name: String, as type: T.Type) -> T? {
        var size = MemoryLayout<T>.size
        let pointer = UnsafeMutableRawPointer.allocate(
            byteCount: size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        // The allocation is uninitialised, and a short write would leave the
        // struct's tail as heap garbage — require the kernel to fill it
        // exactly. Every current caller reads a fixed-layout struct, where a
        // size mismatch means the layout is wrong, not that less data is fine.
        guard sysctlbyname(name, pointer, &size, nil, 0) == 0,
              size == MemoryLayout<T>.size
        else { return nil }
        return pointer.load(as: T.self)
    }

    static func bootTime() -> Date? {
        var timeValue = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &timeValue, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(timeValue.tv_sec)
            + Double(timeValue.tv_usec) / 1_000_000)
    }
}

/// One-shot description of the machine. Everything here is stable for the
/// lifetime of the process apart from `uptime`, which is derived on read.
enum HostInfo {
    static let current: HostDescription = build()

    private static func build() -> HostDescription {
        var description = HostDescription()

        description.modelIdentifier = Sysctl.string("hw.model") ?? "Mac"
        description.chipName = Sysctl.string("machdep.cpu.brand_string")
            ?? Sysctl.string("hw.model")
            ?? "Unknown CPU"
        description.logicalCores = Sysctl.integer("hw.logicalcpu") ?? 0
        description.physicalCores = Sysctl.integer("hw.physicalcpu") ?? 0
        description.memoryBytes = Sysctl.uint64("hw.memsize") ?? 0
        description.bootTime = Sysctl.bootTime() ?? Date()

        // On Apple silicon `perflevel0` is the performance cluster and
        // `perflevel1` the efficiency cluster. Intel Macs expose neither.
        let levelCount = Sysctl.integer("hw.nperflevels") ?? 1
        if levelCount >= 2 {
            description.performanceCores = Sysctl.integer("hw.perflevel0.logicalcpu") ?? 0
            description.efficiencyCores = Sysctl.integer("hw.perflevel1.logicalcpu") ?? 0
            description.isAppleSilicon = true
        } else {
            description.performanceCores = description.logicalCores
            description.efficiencyCores = 0
            description.isAppleSilicon = false
        }

        let version = ProcessInfo.processInfo.operatingSystemVersion
        description.osVersion = "\(version.majorVersion).\(version.minorVersion)"
            + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")

        description.modelName = marketingName() ?? description.modelIdentifier

        return description
    }

    /// Apple silicon exposes a human-readable model name in the device tree.
    /// Intel Macs (and any future layout change) fall back to `hw.model`.
    private static func marketingName() -> String? {
        for path in ["IODeviceTree:/product", "IOService:/AppleARMPE/product"] {
            let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
            guard entry != 0 else { continue }
            defer { IOObjectRelease(entry) }
            guard let raw = IORegistryEntryCreateCFProperty(
                entry, "product-name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() else { continue }
            if let data = raw as? Data {
                let name = String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
                if !name.isEmpty { return name }
            }
            if let name = raw as? String, !name.isEmpty { return name }
        }
        return nil
    }

    /// Core layout in `host_processor_info` order.
    ///
    /// The perf-level counts say how many cores of each kind there are, not
    /// where they sit. One die numbers its low tier first, so the counts were
    /// laid out as all efficiency then all performance — but an Ultra repeats
    /// that layout per die. An M5 Ultra numbers its CPUs 0–9 M, 10–14 P,
    /// 15–24 M, 25–29 P, and the one-die layout filed five of its P cores as
    /// efficiency and five M cores as performance, so both cluster loads
    /// averaged the wrong cores. The device tree names each CPU's cluster
    /// type against its logical id, the index the load counters use; the
    /// one-die layout stays as the fallback where that cannot be read or does
    /// not add up to the perf-level counts.
    static func coreKinds() -> [CoreKind] {
        let host = current
        guard host.isAppleSilicon, host.efficiencyCores + host.performanceCores == host.logicalCores
        else {
            return Array(repeating: .unknown, count: max(host.logicalCores, 1))
        }
        if let layout = deviceTreeCoreKinds(count: host.logicalCores),
           layout.filter({ $0 == .efficiency }).count == host.efficiencyCores,
           layout.filter({ $0 == .performance }).count == host.performanceCores {
            return layout
        }
        return Array(repeating: .efficiency, count: host.efficiencyCores)
            + Array(repeating: .performance, count: host.performanceCores)
    }

    /// Each logical CPU's tier from the `cluster-type` of its node under
    /// `/cpus`: of the two types present, the lower is efficiency and the
    /// higher performance — `E` and `P` through M4, and on the M5 Ultra `M`
    /// (perflevel1, "Performance") and `P` (perflevel0, "Super"). `nil`
    /// unless every CPU below `count` appears exactly once with one of two
    /// known types.
    private static func deviceTreeCoreKinds(count: Int) -> [CoreKind]? {
        let tiers: [UInt8] = Array("EMP".utf8)
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0, count > 0 else { return nil }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &children) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(children) }

        var types = [UInt8?](repeating: nil, count: count)
        while case let cpu = IOIteratorNext(children), cpu != 0 {
            defer { IOObjectRelease(cpu) }
            guard let id = registryInteger(cpu, "logical-cpu-id") else { continue }
            guard id >= 0, id < count, types[id] == nil,
                  let type = registryBytes(cpu, "cluster-type")?.first,
                  tiers.contains(type)
            else { return nil }
            types[id] = type
        }
        let present = tiers.filter { types.contains($0) }
        guard !types.contains(nil), present.count == 2 else { return nil }
        return types.map { $0 == present[0] ? .efficiency : .performance }
    }

    /// A device-tree number, published either as a number or as raw
    /// little-endian bytes.
    private static func registryInteger(_ entry: io_registry_entry_t, _ key: String) -> Int? {
        guard let value = IORegistryEntryCreateCFProperty(
            entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        guard let data = value as? Data, (1...8).contains(data.count) else { return nil }
        return data.reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    private static func registryBytes(_ entry: io_registry_entry_t, _ key: String) -> Data? {
        let value = IORegistryEntryCreateCFProperty(
            entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        if let data = value as? Data { return data }
        return (value as? String).map { Data($0.utf8) }
    }
}

/// Decides when a slower job that can only run on an engine tick is due.
///
/// Ticks are scheduled `refreshInterval` apart with leeway, and measured on
/// the uptime clock consecutive ticks land a few milliseconds either side of
/// the nominal spacing — about half of them short. A gate written as
/// `elapsed >= period` therefore fails on roughly every other tick that
/// should pass it: a 2 s cadence on a 1 s refresh ran at 2 s or 3 s at
/// random, the process table refreshed on alternate ticks while the dashboard
/// was open, and at the 5 s refresh setting the background process cadence
/// flipped between 5 s and 10 s. The slack absorbs that jitter. It is
/// smaller than any tick spacing the preferences allow, so nothing can fire a
/// whole tick early.
enum Cadence {
    /// The jitter is bounded by the timer's leeway, not by how precisely GCD
    /// usually fires: every tick may land anywhere up to the leeway late, so
    /// two consecutive ticks can be a whole leeway closer together than
    /// nominal. `MetricsEngine.restart` grants up to 250 ms at the slower
    /// refresh settings — 200 ms at two seconds — and the tenth of a second
    /// this used to be let the two-second thermal and power jobs slip to four
    /// seconds whenever the system spent its leeway. Above the largest
    /// leeway, below the shortest refresh interval (half a second).
    static let slack: TimeInterval = 0.3

    /// Whether a job last run at `last` (uptime; `nil` for never) is due
    /// again at `now`, given it should run every `period` seconds.
    static func isDue(
        _ last: TimeInterval?, every period: TimeInterval, at now: TimeInterval
    ) -> Bool {
        guard let last else { return true }
        return now - last >= period - slack
    }
}
