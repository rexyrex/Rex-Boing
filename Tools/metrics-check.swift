import AppKit
import IOKit
import Foundation

// Exercises the live, unprivileged telemetry paths without launching the menu
// bar UI. It is intentionally a host smoke test rather than a golden-value
// test: exact readings change underneath it, but availability, finiteness,
// ranges and internally related counts must always hold.
//
//   swiftc -O -o /tmp/metrics-check \
//     -framework AppKit -framework IOKit -framework SystemConfiguration \
//     RexBoing/Metrics/Snapshot.swift RexBoing/Metrics/Format.swift \
//     RexBoing/Metrics/UsageLedger.swift \
//     RexBoing/Metrics/Samplers/Sysctl.swift \
//     RexBoing/Metrics/Samplers/CPUSampler.swift \
//     RexBoing/Metrics/Samplers/MemorySampler.swift \
//     RexBoing/Metrics/Samplers/GPUSampler.swift \
//     RexBoing/Metrics/Samplers/GPUBusyMeter.swift \
//     RexBoing/Metrics/Samplers/SMCService.swift \
//     RexBoing/Metrics/Samplers/HIDSensors.swift \
//     RexBoing/Metrics/Samplers/ThermalSampler.swift \
//     RexBoing/Metrics/Samplers/IOReportSampler.swift \
//     RexBoing/Metrics/Samplers/SystemPowerSampler.swift \
//     RexBoing/Metrics/Samplers/IOSampler.swift \
//     RexBoing/Metrics/Samplers/BatterySampler.swift \
//     RexBoing/Metrics/Samplers/ProcessSampler.swift \
//     RexBoing/Metrics/Samplers/SleepAssertionSampler.swift \
//     Tools/metrics-check.swift
//   /tmp/metrics-check
@main
enum MetricsCheck {
    /// Bytes in and out of an interface since boot, as `netstat -ib` prints them.
    static func netstatBytes(_ name: String) -> (rx: UInt64, tx: UInt64)? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-ibn", "-I", name]
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        // The link row ends: Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll. Its
        // address column can be empty, so count from the end.
        guard let row = output.split(separator: "\n").first(where: { $0.contains("<Link#") }) else { return nil }
        let fields = row.split(separator: " ")
        guard fields.count >= 8, let rx = UInt64(fields[fields.count - 5]),
              let tx = UInt64(fields[fields.count - 2]) else { return nil }
        return (rx, tx)
    }

    static func main() {
        let cpu = CPUSampler()
        let memory = MemorySampler()
        let gpu = GPUSampler()
        let gpuClients = GPUProcessAttribution()
        let thermal = ThermalSampler()
        let power = IOReportSampler()
        let systemPower = SystemPowerSampler()
        let network = NetworkSampler()
        let disk = DiskSampler()
        let battery = BatterySampler()
        let processes = ProcessSampler()
        let sleepAssertions = SleepAssertionSampler()

        // Prime every counter-based source, then give it one real window.
        _ = cpu.sample()
        _ = memory.sample(interval: 0.5)
        _ = network.sample(interval: 0.5)
        _ = disk.sample(interval: 0.5)
        _ = processes.sample(interval: 0.5)
        let firstWalk = gpuClients.walk()
        _ = gpu.sample(clients: firstWalk)
        Thread.sleep(forTimeInterval: 0.55)

        var timings: [(String, Double)] = []
        func measured<T>(_ name: String, _ work: () -> T) -> T {
            let start = ProcessInfo.processInfo.systemUptime
            let value = work()
            timings.append((name, (ProcessInfo.processInfo.systemUptime - start) * 1_000))
            return value
        }

        let cpuReading = measured("CPU") { cpu.sample() }
        let memoryReading = measured("memory") { memory.sample(interval: 0.55) }
        let walk = measured("GPU walk") { gpuClients.walk() }
        let gpuReading = measured("GPU") { gpu.sample(clients: walk) }
        let thermalReading = measured("thermal") { thermal.sample(detailed: true) }
        let powerReading = measured("power") {
            power?.sample(interval: 0.55) ?? IOReportSampler.Reading()
        }
        let systemPowerReading = measured("sys power") {
            systemPower?.sample() ?? SystemPowerSampler.Reading()
        }
        let networkReading = measured("network") { network.sample(interval: 0.55) }
        let diskReading = measured("disk") { disk.sample(interval: 0.55) }
        let batteryReading = measured("battery") { battery.sample() }
        let processReading = measured("processes") { processes.sample(interval: 0.55).metrics }
        let sleepReading = measured("assertions") { sleepAssertions.sample() }

        var failures = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if condition() {
                print("PASS  \(message)")
            } else {
                failures += 1
                print("FAIL  \(message)")
            }
        }

        check(cpuReading.total.isFinite && (0...1).contains(cpuReading.total),
              "CPU total is finite and in range")
        check(cpuReading.perCore.count == HostInfo.current.logicalCores,
              "CPU returned one reading per logical core")
        check(cpuReading.processCount > 0 && cpuReading.threadCount >= cpuReading.processCount,
              "kernel task/thread totals are populated")

        // Each core's kind against the device tree, read here independently:
        // every core of one cluster type under one kind, the types under
        // different kinds. An Ultra numbers its cores die by die, which the
        // old all-efficiency-then-all-performance layout got wrong.
        let host = HostInfo.current
        let kinds = cpuReading.coreKinds
        var kindsByType: [UInt8: Set<CoreKind>] = [:]
        let cpuNodes = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        var cpuChildren: io_iterator_t = 0
        if cpuNodes != 0,
           IORegistryEntryGetChildIterator(cpuNodes, "IODeviceTree", &cpuChildren) == KERN_SUCCESS {
            while case let node = IOIteratorNext(cpuChildren), node != 0 {
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(node, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue()
                }
                if let id = (property("logical-cpu-id") as? NSNumber)?.intValue,
                   kinds.indices.contains(id),
                   let type = (property("cluster-type") as? Data)?.first {
                    kindsByType[type, default: []].insert(kinds[id])
                }
                IOObjectRelease(node)
            }
            IOObjectRelease(cpuChildren)
        }
        if cpuNodes != 0 { IOObjectRelease(cpuNodes) }
        check(kindsByType.count < 2 || (kindsByType.values.allSatisfy { $0.count == 1 }
                && Set(kindsByType.values.compactMap(\.first)).count == kindsByType.count),
              "core kinds follow the device tree's cluster types")
        check(!host.isAppleSilicon
                || host.efficiencyCores + host.performanceCores != host.logicalCores
                || (kinds.filter { $0 == .efficiency }.count == host.efficiencyCores
                    && kinds.filter { $0 == .performance }.count == host.performanceCores),
              "core kinds add up to the perf-level counts")

        check(memoryReading.total == HostInfo.current.memoryBytes,
              "memory total matches the host")
        check(memoryReading.used <= memoryReading.total,
              "memory used does not exceed physical memory")
        check(memoryReading.fractionUsed.isFinite && (0...1).contains(memoryReading.fractionUsed),
              "memory fraction is finite and in range")
        check(memoryReading.swap.inRate.isFinite && memoryReading.swap.inRate >= 0
                && memoryReading.swap.outRate.isFinite && memoryReading.swap.outRate >= 0,
              "swap rates are finite and non-negative")

        check(!gpuReading.available || (0...1).contains(gpuReading.utilization),
              "GPU is unavailable or has a valid utilisation")
        if let firstWalk, let walk, !walk.clients.isEmpty {
            check(walk.clients.allSatisfy { id, client in
                client.pid > 0 && client.nanoseconds >= firstWalk.clients[id]?.nanoseconds ?? 0
            }, "the GPU's clients are named and their times only grow")
            let ran = walk.clients.reduce(0.0) { total, entry in
                let before = firstWalk.clients[entry.key]?.nanoseconds ?? 0
                return total + Double(entry.value.nanoseconds - min(before, entry.value.nanoseconds)) / 1e9
            }
            print(String(format: "      %d clients ran up %.3f s of GPU time", walk.clients.count, ran))
        }
        check(thermalReading.sensors.allSatisfy {
            $0.celsius.isFinite && $0.celsius > -50 && $0.celsius < 150
        }, "temperature sensors are finite and plausible")
        check(thermalReading.fans.allSatisfy {
            $0.rpm.isFinite && $0.rpm >= 0 && $0.maxRPM >= $0.minRPM
        }, "fan readings are finite and internally consistent")
        check([
            powerReading.power.cpuWatts,
            powerReading.power.gpuWatts,
            powerReading.power.aneWatts,
            powerReading.power.packageWatts,
        ].compactMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 },
        "power readings are finite and non-negative")
        // A machine that is on draws real watts, so where the rail exists at
        // all its reading has a meaningful floor, unlike the per-block rails.
        check(systemPower == nil || systemPowerReading.systemTotalWatts
                .map { $0.isFinite && $0 > 0.1 && $0 < 500 } == true,
              "system rail is absent or reads plausible whole-machine watts")
        // Pure: which rail headlines. A system rail the firmware leaves at
        // 0 W (some desktops) gives way to the input rail, never to "0 W".
        check(SystemPowerSampler.total(system: 35) { 99 } == 35
                && SystemPowerSampler.total(system: 0) { 21 } == 21
                && SystemPowerSampler.total(system: nil) { 21 } == 21
                && SystemPowerSampler.total(system: 0) { 0 } == nil
                && SystemPowerSampler.total(system: nil) { nil } == nil,
              "a dead system rail gives way to the input rail, and never reads 0 W")
        check(systemPowerReading.dcInWatts.map { $0.isFinite && $0 > 0 } != false,
              "DC-in rail is absent or positive")

        // Pure: the headline temperature's subset calibration. A whole pass
        // measures how far the essential subset sits from the full set; a
        // subset pass is shifted by that; a pass that read beyond the subset
        // but missed one probe is a whole pass, not a subset pass plus the
        // offset on top.
        func pass(total: Int, _ readings: [(Double, Bool)]) -> ThermalSampler.CategoryMean {
            var mean = ThermalSampler.CategoryMean()
            mean.total = total
            for (celsius, inSubset) in readings { mean.add(celsius, inSubset: inSubset) }
            return mean
        }
        var offset: Double?
        let whole = pass(total: 4, [(50, true), (52, false), (54, false), (56, false)])
            .headline(offset: &offset)
        check(whole == 53 && offset == 3, "a whole pass reads the mean and the subset's offset")
        let subsetOnly = pass(total: 4, [(51, true)]).headline(offset: &offset)
        check(subsetOnly == 54 && offset == 3, "a subset pass is calibrated by that offset")
        let nearlyWhole = pass(total: 4, [(51, true), (53, false), (55, false)])
            .headline(offset: &offset)
        check(nearlyWhole == 53 && offset == 2,
              "a pass missing one probe is the whole set's mean, without the subset offset")
        check([
            powerReading.efficiencyClockMHz,
            powerReading.performanceClockMHz,
            powerReading.gpuClockMHz,
        ].compactMap { $0 }.allSatisfy { $0.isFinite && $0 > 0 },
        "clock readings are absent or finite and positive")
        check(networkReading.rxBytesPerSecond.isFinite
                && networkReading.rxBytesPerSecond >= 0
                && networkReading.txBytesPerSecond.isFinite
                && networkReading.txBytesPerSecond >= 0,
              "network rates are finite and non-negative")
        // netstat is Apple's own, so macOS always gives it the whole counters.
        // A source that is cut to 32 bits for other programs reads low here as
        // soon as the interface has moved 4 GiB.
        // The primary interface can be a VPN's tunnel, so the first Ethernet or
        // Wi-Fi port is held to it as well.
        for name in Set([networkReading.primaryInterface ?? "en0", "en0"]) where if_nametoindex(name) != 0 {
            let index = Int32(if_nametoindex(name))
            let before = NetworkSampler.counters(of: name, index: index)
            let shown = netstatBytes(name)
            let after = NetworkSampler.counters(of: name, index: index)
            if let before, let shown, let after {
                check(before.ifi_ibytes <= shown.rx + 1024 && shown.rx <= after.ifi_ibytes
                        && before.ifi_obytes <= shown.tx + 1024 && shown.tx <= after.ifi_obytes,
                      "\(name)'s byte counters are the whole ones netstat shows"
                        + " (\(after.ifi_ibytes) in, \(after.ifi_obytes) out)")
            } else {
                check(false, "\(name)'s byte counters can be read, here and by netstat")
            }
            check(NetworkSampler.counters(of: "nosuch0", index: index) == nil,
                  "an index that now belongs to another interface reads as nothing")
        }
        check(diskReading.readBytesPerSecond.isFinite
                && diskReading.readBytesPerSecond >= 0
                && diskReading.writeBytesPerSecond.isFinite
                && diskReading.writeBytesPerSecond >= 0,
              "disk rates are finite and non-negative")
        check(diskReading.capacity == 0 || diskReading.available <= diskReading.capacity,
              "volume capacity is internally consistent")

        // Disk images are file-backed block drivers; their traffic is already
        // counted on the volume holding the file, so throughput skips them.
        // Every image mounted on this Mac must be recognised, and the boot
        // drive must not be.
        var images = 0, physical = 0, misjudged = 0
        var drivers: io_iterator_t = 0
        if IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &drivers) == KERN_SUCCESS {
            while case let drive = IOIteratorNext(drivers), drive != 0 {
                let characteristics = IORegistryEntrySearchCFProperty(
                    drive, kIOServicePlane, "Protocol Characteristics" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? NSDictionary
                let location = characteristics?["Physical Interconnect Location"] as? String
                let virtual = DiskSampler.isVirtual(drive)
                if location == "File" { images += 1; if !virtual { misjudged += 1 } }
                if location == "Internal" { physical += 1; if virtual { misjudged += 1 } }
                IOObjectRelease(drive)
            }
            IOObjectRelease(drivers)
        }
        check(misjudged == 0,
              "disk images are left out of throughput, internal drives kept (\(images) images, \(physical) internal)")

        check(processReading.count > 0, "process enumeration returned rows")
        check(processReading.count <= cpuReading.processCount + 64,
              "process enumeration agrees with the kernel task count")
        check(processReading.leaders.values.joined().allSatisfy {
            $0.cpuPercent.isFinite && $0.cpuPercent >= 0
                && $0.gpuPercent.isFinite && $0.gpuPercent >= 0
                && $0.diskBytesPerSecond.isFinite && $0.diskBytesPerSecond >= 0
        }, "ranked process rates are finite and non-negative")
        check(!batteryReading.present || (0...1).contains(batteryReading.percentage),
              "battery is absent or has a valid charge fraction")
        check(!sleepReading.sampled || sleepReading.blockers.allSatisfy {
            $0.pid > 0 && !$0.name.isEmpty
                && ($0.preventsDisplaySleep || $0.preventsSystemSleep)
        }, "sleep assertions are absent or internally consistent")

        print("\nReadings")
        print(String(
            format: "CPU %.1f%% · %d tasks · %d threads",
            cpuReading.total * 100, cpuReading.processCount, cpuReading.threadCount))
        print("Cores \(kinds.map(\.rawValue).joined())")
        print("Memory \(Format.bytes(memoryReading.used)) of \(Format.bytes(memoryReading.total))")
        print("GPU \(gpuReading.available ? Format.percent(gpuReading.utilization) : "unavailable")")
        print("Thermals \(thermalReading.sensors.count) sensors · "
            + "\(thermalReading.fans.count) fans")
        // Blocks whose counters have not published inside the window read
        // "not publishing" — on macOS 27 that can be every mJ channel.
        func watts(_ value: Double?) -> String { value.map(Format.watts) ?? "not publishing" }
        print("Package power \(watts(powerReading.power.packageWatts)) · "
            + "CPU \(watts(powerReading.power.cpuWatts)) · "
            + "GPU \(watts(powerReading.power.gpuWatts))")
        func clock(_ value: Double?) -> String { value.map(Format.frequency) ?? "unavailable" }
        print("Clocks E \(clock(powerReading.efficiencyClockMHz)) · "
            + "P \(clock(powerReading.performanceClockMHz)) · "
            + "GPU \(clock(powerReading.gpuClockMHz))")
        print("System power "
            + (systemPowerReading.systemTotalWatts.map(Format.watts) ?? "unavailable")
            + (systemPowerReading.dcInWatts.map { " · DC in " + Format.watts($0) } ?? ""))
        print("Network \(networkReading.primaryInterface ?? "—") · "
            + "↓\(Format.rate(networkReading.rxBytesPerSecond)) "
            + "↑\(Format.rate(networkReading.txBytesPerSecond))")
        print("Disk \(Format.rate(diskReading.readBytesPerSecond)) read · "
            + "\(Format.rate(diskReading.writeBytesPerSecond)) written")
        print("Processes \(processReading.count) enumerated")

        print("\nSampler time")
        for (name, milliseconds) in timings {
            print(String(format: "%-10@ %7.2f ms", name as NSString, milliseconds))
        }

        print(failures == 0 ? "\nPASS" : "\nFAIL: \(failures) check(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
