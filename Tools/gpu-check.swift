import Foundation

// Drives `GPUBusyMeter` with clients whose GPU work is known, credited the way
// the driver credits it: when each piece completes.
//
//   swiftc -O -o /tmp/gpu-check \
//     RexBoing/Metrics/Samplers/GPUBusyMeter.swift Tools/gpu-check.swift && /tmp/gpu-check

struct Work {
    private(set) var jobs: [(client: UInt64, start: Double, end: Double)] = []
    private(set) var end: Double = 0

    mutating func run(_ client: UInt64, _ duration: Double) {
        jobs.append((client, end, end + duration))
        end += duration
    }
    mutating func rest(_ duration: Double) { end += duration }

    /// Load in pieces of a millisecond or so, as a desktop makes it.
    mutating func desktop(_ duration: Double, share: Double) {
        let until = end + duration
        while end < until { run(1, 0.008 * share); rest(0.008 * (1 - share)) }
    }

    func share(from: Double, to: Double) -> Double {
        jobs.reduce(0) { $0 + max(0, min($1.end, to) - max($1.start, from)) } / (to - from)
    }

    /// What a walk sees at `time`. `scale` makes the driver's sums run fast.
    func walk(at time: Double, scale: Double = 1) -> GPUClientWalk {
        // Two clients with years behind them, one of them doing nothing now.
        var seconds: [UInt64: Double] = [1: 16_000, 2: 4_000]
        for job in jobs where job.end <= time { seconds[job.client, default: 0] += (job.end - job.start) * scale }
        var walk = GPUClientWalk()
        for (id, value) in seconds {
            walk.clients[id] = .init(pid: Int32(id), nanoseconds: UInt64(value * 1_000_000_000))
        }
        return walk
    }
}

@main
enum GPUCheck {
    static func main() {
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            print("\(condition ? "PASS" : "FAIL")  \(message)")
            if !condition { failures += 1 }
        }
        typealias Result = (time: Double, truth: Double, shown: Double)
        func run(
            _ work: Work, every step: Double, scale: Double = 1,
            alter: (inout GPUClientWalk, Int) -> Bool = { _, _ in true }
        ) -> [Result] {
            var meter = GPUBusyMeter()
            _ = meter.measure(work.walk(at: 0), at: 1_000)
            var results: [Result] = []
            for index in 1...Int(work.end / step) {
                let time = Double(index) * step
                var walk = work.walk(at: time, scale: scale)
                let made = alter(&walk, index)
                results.append((time, work.share(from: time - step, to: time),
                                meter.measure(made ? walk : nil, at: 1_000 + time) ?? -1))
            }
            return results
        }
        func worst(_ results: [Result]) -> Double { results.map { abs($0.shown - $0.truth) }.max() ?? 1 }
        func mean(_ results: [Result]) -> Double {
            results.map(\.shown).reduce(0, +) / Double(max(1, results.count))
        }
        func percent(_ value: Double) -> String { String(format: "%.1f%%", value * 100) }

        var light = Work()
        light.desktop(30, share: 0.2)
        let lightResults = run(light, every: 1)
        check(worst(lightResults) < 0.01, "light load reads its share (worst error \(percent(worst(lightResults))))")

        // A model answering in short bursts over a desktop: the case the
        // driver's counter reads as nearly full.
        for step in [0.5, 1, 2, 5] {
            var bursts = Work()
            while bursts.end < 60 {
                for _ in 0..<30 { bursts.run(7, 0.010) }
                bursts.desktop(0.47, share: 0.15)
            }
            let results = run(bursts, every: step)
            check(worst(results) < 0.03,
                  "bursts read their share every \(step) s, not their peak "
                      + "(mean \(percent(mean(results))), worst error \(percent(worst(results))))")
        }

        // Full load, where the clients' times add up to a little more than the
        // clock. None of the excess may outlast it.
        var full = Work()
        for _ in 0..<30_000 { full.run(7, 0.010) }
        full.desktop(20, share: 0.2)
        let fullResults = run(full, every: 1, scale: 1.015)
        check(fullResults.filter { $0.time <= 300 }.allSatisfy { $0.shown > 0.98 }, "full load reads 100% throughout")
        check(fullResults.filter { $0.time > 301 }.allSatisfy { abs($0.shown - 0.2) < 0.02 },
              "and five minutes of it leave nothing behind")

        // Jobs longer than a sample, credited in a lump when each is done.
        var jobs = Work()
        jobs.desktop(10, share: 0.1)
        for _ in 0..<20 { jobs.run(7, 2.2) }
        jobs.desktop(20, share: 0.1)
        let jobResults = run(jobs, every: 0.5)
        // How the jobs fall across the samples can leave a window without a
        // finished one. Once that has put the credit a sample behind, it does
        // not happen again, so the whole run falls short by one sample at most.
        for step in [0.5, 1, 2] {
            let steady = run(jobs, every: step).filter { $0.time > 12.2 + step && $0.time < 54 }
            let missing = steady.reduce(0) { $0 + (1 - $1.shown) * step }
            check(steady.count > 15 && missing < step + 0.001,
                  "back-to-back jobs of 2.2 s read as steady work every \(step) s, short by one sample at most "
                      + "(\(String(format: "%.1f", missing)) s in \(Int(Double(steady.count) * step)))")
        }
        check(jobResults.filter { $0.time > 57 }.allSatisfy { abs($0.shown - 0.1) < 0.02 },
              "and are over one job after the last")
        check(abs(mean(jobResults) - jobs.share(from: 0, to: jobs.end)) < 0.005,
              "with the right average (\(percent(mean(jobResults))) of \(percent(jobs.share(from: 0, to: jobs.end))))")

        var spaced = Work()
        for _ in 0..<20 { spaced.run(7, 2.2); spaced.rest(0.8) }
        let spacedResults = run(spaced, every: 0.5)
        check(spacedResults.allSatisfy { (0...1).contains($0.shown) }
                && abs(mean(spacedResults) - 2.2 / 3) < 0.03,
              "spaced jobs keep their average (\(percent(mean(spacedResults))) of \(percent(2.2 / 3)))")

        // The driver leaves a client out of some walks, history and all.
        let gappy = run(light, every: 1) { walk, index in
            if (10...14).contains(index) { walk.clients[2] = nil }
            return true
        }
        check(worst(gappy) < 0.01, "a client that returns is not credited with its past")
        var newcomer = Work()
        newcomer.desktop(10, share: 0.1)
        for _ in 0..<50 { newcomer.run(9, 0.010) }
        newcomer.desktop(10, share: 0.1)
        check(worst(run(newcomer, every: 1)) < 0.02, "a new client's first work counts")
        let failed = run(light, every: 1) { _, index in index != 12 }
        check(worst(failed) < 0.01, "a failed walk holds the last share, and the next covers both windows")

        var meter = GPUBusyMeter()
        check(meter.measure(nil, at: 0) == nil && meter.measure(GPUClientWalk(), at: 1) == nil,
              "without clients there is no share")
        check(meter.measure(light.walk(at: 1), at: 2) == nil, "the first walk has no window")
        check(meter.measure(light.walk(at: 2), at: 3) != nil, "the second has")
        check(meter.measure(light.walk(at: 3), at: 4, rebase: true) == nil, "a rebase publishes nothing across the gap")
        check(meter.measure(light.walk(at: 4), at: 5) != nil, "and resumes after it")
        check(meter.measure(light.walk(at: 29), at: 36) == nil, "a window past 30 s publishes nothing")
        check(abs((meter.measure(light.walk(at: 30), at: 37) ?? 1) - 0.2) < 0.01, "and carries nothing out of it")
        check(meter.measure(nil, at: 38) != nil && meter.measure(nil, at: 70) == nil,
              "walks that keep failing end in no share, not an old one")

        print(failures == 0 ? "\nPASS" : "\nFAIL: \(failures) check(s)")
        exit(failures == 0 ? 0 : 1)
    }
}
