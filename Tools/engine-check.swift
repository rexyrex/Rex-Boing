import AppKit
import Foundation

// Compile with all Rex Boing Swift sources except RexBoingApp.swift. Runs against
// live samplers without creating a status item or changing app preferences.
@main
struct EngineCheck {
    @MainActor static func main() async {
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            print("\(condition ? "PASS" : "FAIL")  \(message)")
            if !condition { failures += 1 }
        }
        let disk = DiskSampler()
        check(disk.sample(interval: 1, includeCapacity: false).capacity == 0,
              "background disk sampling does not resolve volume capacity")
        var metadata = DiskMetrics()
        disk.refreshCapacity(in: &metadata)
        check(metadata.capacity > 0, "dashboard can resolve capacity independently")
        check(disk.sample(interval: 1, includeCapacity: false).capacity == metadata.capacity,
              "background samples retain previously resolved capacity")

        let engine = MetricsEngine()
        engine.beginLiveProcessSampling()
        func waitForSample(after timestamp: Date) async -> Bool {
            for _ in 0..<200 {
                if engine.snapshot.timestamp > timestamp && engine.hasReceivedFirstSample {
                    return true
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return false
        }
        var timestamp = engine.snapshot.timestamp
        check(await waitForSample(after: timestamp), "engine produces its first sample")
        timestamp = engine.snapshot.timestamp
        check(await waitForSample(after: timestamp), "engine records an ordinary sample")
        check(engine.history.cpu.count > 0, "ordinary samples enter graph history")
        engine.setSamplingPaused(true)
        try? await Task.sleep(for: .milliseconds(300))
        timestamp = engine.snapshot.timestamp
        let count = engine.history.cpu.count
        engine.setSamplingPaused(false)
        engine.refreshNow()
        check(await waitForSample(after: timestamp), "engine resumes after a short display pause")
        check(engine.history.cpu.count == count, "resumed window does not enter graph history")
        check(engine.snapshot.processes.interval > 30,
              "process-only refresh cannot record the unobserved pause window")
        timestamp = engine.snapshot.timestamp
        check(await waitForSample(after: timestamp), "normal sampling continues after resync")
        check(engine.history.cpu.count == count + 1, "valid post-resync history resumes")
        let minuteSamples = engine.minuteHistory
            .buckets(.cpu, from: Date(timeIntervalSince1970: 0), through: Date())
            .reduce(0) { $0 + $1.count }
        check(minuteSamples == engine.history.cpu.count,
              "the minute tier records exactly the samples graph history does")

        // An agent's lease: detailed sampling that also outlasts display sleep.
        engine.setSamplingPaused(true)
        try? await Task.sleep(for: .milliseconds(300))
        timestamp = engine.snapshot.timestamp
        try? await Task.sleep(for: .milliseconds(1500))
        check(engine.snapshot.timestamp == timestamp && engine.isSamplingPaused,
              "display sleep pauses sampling while no agent is asking")
        engine.beginAgentSampling()
        check(!engine.isSamplingPaused, "an agent's lease resumes sampling through display sleep")
        check(!engine.latestTickIsDetailed, "a tick from before the lease does not count as detailed")
        var fresh = false
        for _ in 0..<200 {
            if engine.latestTickIsDetailed, engine.latestTickHasRates { fresh = true; break }
            try? await Task.sleep(for: .milliseconds(25))
        }
        check(fresh, "a lease yields a detailed sample with valid rates")
        check(engine.detailedSamplingSince != nil, "the lease says since when sampling has been detailed")
        check(engine.snapshot.sleep.sampled, "a detailed sample carries the sleep assertions")
        engine.endAgentSampling()
        check(engine.isSamplingPaused && engine.detailedSamplingSince == nil && !engine.latestTickIsDetailed,
              "ending the lease hands back detailed sampling and the pause")
        engine.endLiveProcessSampling()
        exit(failures == 0 ? 0 : 1)
    }
}
