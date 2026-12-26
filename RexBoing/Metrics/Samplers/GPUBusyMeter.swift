import Foundation

/// One pass over the accelerator's clients: the GPU time each has run up.
struct GPUClientWalk {
    struct Client {
        var pid: Int32
        var nanoseconds: UInt64
    }

    /// By IORegistry entry ID, which is not reused while the Mac is up.
    var clients: [UInt64: Client] = [:]

    var nanosecondsByPID: [Int32: UInt64] {
        clients.values.reduce(into: [:]) { totals, client in
            let (sum, overflow) = totals[client.pid, default: 0]
                .addingReportingOverflow(client.nanoseconds)
            totals[client.pid] = overflow ? .max : sum
        }
    }
}

/// The share of a sampling window the GPU spent working: the GPU time all its
/// clients ran up in it.
///
/// The accelerator's own `Device Utilization %` is not that share. It behaves
/// like a recent peak: on an M5 Ultra a load that kept the GPU busy 46% of the
/// time read 94–100% on every sample, so a language model answering in short
/// bursts looked like one that never paused. It also depends on who else reads
/// it — a second monitor polling it makes the first one see zeros.
///
/// A client is credited when a piece of work *completes*, so a job of two
/// seconds adds nothing while it runs and then two seconds at once. What does
/// not fit in the window it arrives in is carried into the next ones. A run of
/// long jobs so reads as the steady load it is, one job late and with at most
/// one sample's worth missing near its start, and the average is right.
struct GPUBusyMeter {
    /// Each client's last known time. One that a walk leaves out is remembered
    /// for a while: drivers omit a client now and then, and on its return it
    /// would otherwise be credited with everything it ever did.
    private var known: [UInt64: (nanoseconds: UInt64, seen: TimeInterval)] = [:]
    private static let remembered: TimeInterval = 60

    private var lastTime: TimeInterval?
    private var lastShare: Double?
    /// GPU seconds credited but not yet shown.
    private var carried: Double = 0
    /// How far short of the clock the credit of recent windows fell. Work
    /// credited late was done in there, so no more than that is ever carried:
    /// at full load the clients add up to a hair over the clock in every
    /// window, and hours of that must not linger.
    private var shortfalls: [(end: TimeInterval, seconds: Double)] = []
    private static let longestJob: TimeInterval = 10

    /// Longest window a share is worth publishing for, as in every sampler.
    private static let longestWindow: TimeInterval = 30

    /// The share of the time since the previous walk, 0...1, or `nil` where
    /// there is none to measure from. A `nil` walk is one that failed: the last
    /// share stands, and the next walk covers its window too. `rebase` starts
    /// over, for a window that spans a sleep.
    mutating func measure(
        _ walk: GPUClientWalk?, at time: TimeInterval, rebase: Bool = false
    ) -> Double? {
        if rebase { self = GPUBusyMeter() }
        if let lastTime, time <= lastTime || time - lastTime > Self.longestWindow {
            self = GPUBusyMeter()
        }
        // WindowServer is always a client, so an empty walk is a failed one.
        guard let walk, !walk.clients.isEmpty else { return lastShare }

        var credited: Double = 0
        for (id, client) in walk.clients {
            // One not seen before was made since the last walk, and all it has
            // done was done since.
            let before = known[id]?.nanoseconds ?? 0
            if client.nanoseconds > before {
                credited += Double(client.nanoseconds - before) / 1_000_000_000
            }
            known[id] = (client.nanoseconds, time)
        }
        known = known.filter { time - $0.value.seen <= Self.remembered }

        guard let previous = lastTime else {
            lastTime = time
            return nil
        }
        lastTime = time
        let window = time - previous
        carried += credited
        let shown = min(window, carried)
        shortfalls.append((time, max(0, window - credited)))
        shortfalls.removeAll { time - $0.end >= Self.longestJob }
        carried = min(carried - shown, shortfalls.reduce(0) { $0 + $1.seconds })
        lastShare = shown / window
        return lastShare
    }
}
