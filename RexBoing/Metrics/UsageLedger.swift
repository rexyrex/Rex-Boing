import Foundation

/// Identity an app's usage is filed under.
///
/// Keyed by the outermost `.app` bundle when the executable lives inside one,
/// so a browser's dozen renderer helpers land on the browser's row rather than
/// on a dozen of their own. Falls back to the executable path, and then to the
/// bare process name — which is all a GPU-only row (another user's process,
/// read off the IORegistry) has to offer. Keys carry a tier prefix so a name
/// can never collide with a path.
public struct AppAttribution: Hashable, Sendable {
    public var key: String
    public var displayName: String
    /// Outermost bundle when known — the icon and Finder anchor.
    public var bundlePath: String?
    /// A representative member executable, for rows without a bundle.
    public var executablePath: String?
}

/// One app's work over one sample window, pre-aggregated across its member
/// processes by the sampler.
public struct AppWorkDelta: Sendable {
    public var attribution: AppAttribution
    public var cpuNanos: UInt64 = 0
    public var energyNanojoules: UInt64 = 0
    public var gpuNanos: UInt64 = 0
    public var diskReadBytes: UInt64 = 0
    public var diskWriteBytes: UInt64 = 0
    public var wakeups: UInt64 = 0
    /// Instantaneous physical footprint summed over member processes — a
    /// gauge, unlike everything above, so the ledger integrates it over time
    /// rather than summing it across samples.
    public var memoryBytes: UInt64 = 0

    /// Whether this sample earns a ledger entry.
    ///
    /// The floors bound what a day of buckets retains: without them every
    /// process that woke a timer once lands in every minute, and the ring
    /// grows several-fold for rows that could never place in any ranking.
    /// Work below them cannot move one either — a millisecond of CPU per
    /// six-second sample is ~0.02% of a core. Wakeups deliberately grant no
    /// entry of their own: nearly every process has a few, and they are kept
    /// as colour for rows that qualified on real work.
    public var isMeasurable: Bool {
        cpuNanos >= 1_000_000
            || energyNanojoules >= 1_000_000
            || gpuNanos >= 1_000_000
            || diskReadBytes &+ diskWriteBytes >= 65_536
            || memoryBytes >= 33_554_432
    }

    /// The counters divided at `fraction` of the sample's window: the first
    /// part takes that share, the second the remainder, so the two always add
    /// back up to the whole. The footprint is a gauge, held through the whole
    /// window, and stays whole in both.
    func split(at fraction: Double) -> (AppWorkDelta, AppWorkDelta) {
        var first = self
        first.cpuNanos = cpuNanos.share(fraction)
        first.energyNanojoules = energyNanojoules.share(fraction)
        first.gpuNanos = gpuNanos.share(fraction)
        first.diskReadBytes = diskReadBytes.share(fraction)
        first.diskWriteBytes = diskWriteBytes.share(fraction)
        first.wakeups = wakeups.share(fraction)
        var second = self
        second.cpuNanos -= first.cpuNanos
        second.energyNanojoules -= first.energyNanojoules
        second.gpuNanos -= first.gpuNanos
        second.diskReadBytes -= first.diskReadBytes
        second.diskWriteBytes -= first.diskWriteBytes
        second.wakeups -= first.wakeups
        return (first, second)
    }
}

/// One app's accumulated work over a span.
public struct AppUsageTotals: Sendable {
    public var cpuNanos: UInt64 = 0
    public var energyNanojoules: UInt64 = 0
    public var gpuNanos: UInt64 = 0
    public var diskReadBytes: UInt64 = 0
    public var diskWriteBytes: UInt64 = 0
    public var wakeups: UInt64 = 0
    /// Time-integral of footprint (byte·seconds). Divide by the report's
    /// covered seconds for the average the row displays.
    public var memoryByteSeconds: UInt64 = 0
    public var peakMemoryBytes: UInt64 = 0

    public mutating func add(_ delta: AppWorkDelta, interval: TimeInterval) {
        cpuNanos.addSaturating(delta.cpuNanos)
        energyNanojoules.addSaturating(delta.energyNanojoules)
        gpuNanos.addSaturating(delta.gpuNanos)
        diskReadBytes.addSaturating(delta.diskReadBytes)
        diskWriteBytes.addSaturating(delta.diskWriteBytes)
        wakeups.addSaturating(delta.wakeups)
        let byteSeconds = Double(delta.memoryBytes) * max(0, interval)
        memoryByteSeconds.addSaturating(
            byteSeconds >= Double(UInt64.max) ? .max : UInt64(byteSeconds))
        peakMemoryBytes = max(peakMemoryBytes, delta.memoryBytes)
    }

    public mutating func merge(_ other: AppUsageTotals) {
        cpuNanos.addSaturating(other.cpuNanos)
        energyNanojoules.addSaturating(other.energyNanojoules)
        gpuNanos.addSaturating(other.gpuNanos)
        diskReadBytes.addSaturating(other.diskReadBytes)
        diskWriteBytes.addSaturating(other.diskWriteBytes)
        wakeups.addSaturating(other.wakeups)
        memoryByteSeconds.addSaturating(other.memoryByteSeconds)
        peakMemoryBytes = max(peakMemoryBytes, other.peakMemoryBytes)
    }

    /// The share of this work done in `fraction` of the time it was recorded
    /// over, assuming it was spread evenly. The peak is a single reading and
    /// is kept as it is.
    func scaled(by fraction: Double) -> AppUsageTotals {
        var scaled = self
        scaled.cpuNanos = cpuNanos.share(fraction)
        scaled.energyNanojoules = energyNanojoules.share(fraction)
        scaled.gpuNanos = gpuNanos.share(fraction)
        scaled.diskReadBytes = diskReadBytes.share(fraction)
        scaled.diskWriteBytes = diskWriteBytes.share(fraction)
        scaled.wakeups = wakeups.share(fraction)
        scaled.memoryByteSeconds = memoryByteSeconds.share(fraction)
        return scaled
    }
}

public struct AppUsageRow: Identifiable, Sendable {
    public var id: String { attribution.key }
    public var attribution: AppAttribution
    public var totals: AppUsageTotals
}

public struct AppUsageReport: Sendable {
    /// The window that was asked for, in seconds.
    public var window: TimeInterval
    /// Seconds of that window actually observed by plausible sample intervals.
    /// Sleep, launch gaps and discarded windows all surface here rather than
    /// silently deflating every figure below. The totals cover exactly these
    /// seconds, so dividing one by the other gives a true average.
    public var coveredSeconds: Double = 0
    /// Start of the oldest recorded bucket inside the window, when any exist —
    /// what lets the card say history begins mid-window instead of implying a
    /// freshly launched app has been watching all along. Never earlier than
    /// the window's own start.
    public var earliestData: Date?
    /// Unranked; each consumer ranks by the metric it is showing.
    public var rows: [AppUsageRow] = []
}

/// Rolling, bucketed account of which app did how much work, kept far enough
/// back to answer "who used the most X over the last N minutes".
///
/// macOS keeps no per-app history an app can ask for after the fact, so the
/// only way to answer that question is to have been recording all along. The
/// ledger accumulates *work* — cpu-nanoseconds, nanojoules, bytes — not rates:
/// summed deltas of cumulative counters are exact over any span regardless of
/// sampling cadence, where averaged rate snapshots would weight a six-second
/// idle interval the same as a busy one-second one, and could only ever see
/// the rows that had made a leaderboard.
///
/// Confined to the engine's serial sampler queue with the same by-construction
/// contract as the sampler core; queries hop through that queue too, so there
/// is no locking here. Everything lives in memory: history starts at launch
/// and costs no disk.
public final class UsageLedger {
    /// One minute per bucket, a day of them. Windows quantise to the minute —
    /// far finer than the questions the ledger exists to answer — and the ring
    /// never reallocates.
    public static let bucketWidth: TimeInterval = 60
    public static let bucketCount = 1440

    private struct Entry {
        var id: Int32
        var totals: AppUsageTotals
    }

    private struct Bucket {
        /// Absolute minute index since the epoch; -1 while the slot is empty.
        /// The stamp, not the slot position, is what a query trusts — a slot
        /// still holding yesterday's minute simply fails the cutoff.
        var stamp: Int64 = -1
        var coveredSeconds: Double = 0
        var entries: [Entry] = []
    }

    private var buckets = [Bucket](repeating: Bucket(), count: UsageLedger.bucketCount)
    /// Bumped on every ring mutation, so a cached ring scan can tell whether
    /// it is still describing the buckets as they stand.
    private var flushGeneration: UInt64 = 0

    /// The minute being accumulated, kept as a dictionary while it is hot and
    /// compacted into the ring when the minute rolls over.
    private var currentStamp: Int64 = -1
    private var currentCovered: Double = 0
    private var current: [Int32: AppUsageTotals] = [:]

    /// Attribution interning. A day of buckets holds the same few dozen apps
    /// over and over; four bytes per entry instead of three strings is most of
    /// the difference between a ledger that costs megabytes and one that
    /// costs tens of them. The tables grow by distinct app, not by time —
    /// a few hundred entries on an ordinary machine, swept only if a workload
    /// of uniquely-pathed binaries pushes them past `internPruneThreshold`.
    private var ids: [String: Int32] = [:]
    private var attributions: [Int32: AppAttribution] = [:]
    /// Monotonic id source. Deliberately not `ids.count`: pruning shrinks the
    /// table, and a count-derived id would then collide with a live one.
    private var nextID: Int32 = 0

    /// Folds one sample's deltas into the minute containing `date`.
    ///
    /// `interval` is the sample's plausible window, which the caller has
    /// already vetted — implausible windows (sleep, clock steps) never reach
    /// the ledger, they just leave coverage behind. An empty delta list still
    /// records: an idle machine was observed idle, and that observation is
    /// exactly what keeps the coverage figure honest.
    public func record(_ deltas: [AppWorkDelta], endingAt date: Date, interval: TimeInterval) {
        let interval = max(0, interval)
        let end = date.timeIntervalSince1970
        let stamp = Self.minute(of: end)

        // A window that began in the previous minute is split at the
        // boundary, in proportion to time: six seconds ending at :02 are four
        // seconds of the minute before and two of this one. Filed whole into
        // the later minute, they made it hold more than a minute of work, and
        // the coverage that work is divided by could not follow it past sixty
        // seconds. Only when the earlier minute is the one being accumulated,
        // or is newer than anything recorded — never reaching back past a
        // clock that stepped backwards.
        let before = Double(stamp) * Self.bucketWidth - (end - interval)
        guard before > 0, before < Self.bucketWidth, currentStamp < stamp else {
            enter(stamp)
            accumulate(deltas, seconds: interval)
            return
        }
        let parts = deltas.map { $0.split(at: before / interval) }
        enter(stamp - 1)
        accumulate(parts.map(\.0), seconds: before)
        // A window ending exactly on the boundary belongs wholly to the
        // minute before; the new one starts with the next sample.
        if interval > before {
            enter(stamp)
            accumulate(parts.map(\.1), seconds: interval - before)
        }
    }

    private static func minute(of seconds: TimeInterval) -> Int64 {
        Int64((seconds / bucketWidth).rounded(.down))
    }

    /// Makes `stamp` the minute being accumulated, flushing the one before.
    private func enter(_ stamp: Int64) {
        guard stamp != currentStamp else { return }
        flushCurrent()
        currentStamp = stamp
        // A clock rollback can revisit a flushed minute. Move its earlier
        // work back into the hot bucket immediately: reports exclude the
        // current stamp from the ring, so leaving it there hides that work
        // until the next rollover.
        if stamp >= 0 {
            let index = Int(stamp % Int64(Self.bucketCount))
            if buckets[index].stamp == stamp {
                current = Dictionary(uniqueKeysWithValues:
                    buckets[index].entries.map { ($0.id, $0.totals) })
                currentCovered = buckets[index].coveredSeconds
                buckets[index] = Bucket()
                flushGeneration &+= 1
            }
        }
    }

    private func accumulate(_ deltas: [AppWorkDelta], seconds: TimeInterval) {
        currentCovered += seconds
        for delta in deltas {
            let id = internID(for: delta.attribution)
            var totals = current[id] ?? AppUsageTotals()
            totals.add(delta, interval: seconds)
            current[id] = totals
        }
    }

    /// Everything recorded inside the trailing `window`, current minute
    /// included.
    ///
    /// Buckets are whole minutes and a window rarely starts on one, so the
    /// oldest minute straddles the window's start. It counts for the share of
    /// it inside the window — work and coverage alike, as if spread evenly
    /// across the minute — rather than whole: whole, a one-minute window
    /// asked at :55 summed nearly two minutes of work and divided it by one,
    /// and every average it fed doubled.
    public func report(window: TimeInterval, now: Date = Date()) -> AppUsageReport {
        var report = AppUsageReport(window: window)
        let nowSeconds = now.timeIntervalSince1970
        let windowStart = nowSeconds - window
        let cutoff = Self.minute(of: windowStart)
        let nowStamp = Self.minute(of: nowSeconds)

        // The ring's contribution changes only when a minute is flushed or the
        // window's bucket bounds move — once a minute, not once a query. The
        // dashboard re-queries on every fresh process table, and folding all
        // 1440 buckets each time put a 24-hour scan on the sampler queue at
        // the process cadence; the memo reduces that to one scan per minute
        // plus a fold of the small in-progress dictionary per query.
        let key = RingScanKey(
            window: window, cutoff: cutoff, nowStamp: nowStamp,
            currentStamp: currentStamp, flushGeneration: flushGeneration)
        let ring: RingScan
        if let cached = cachedRingScan, cached.key == key {
            ring = cached.scan
        } else {
            ring = scanRing(cutoff: cutoff, nowStamp: nowStamp)
            cachedRingScan = (key, ring)
        }

        var merged = ring.merged
        var covered = ring.covered
        var earliest = ring.earliest
        let boundaryShare = Self.share(
            ofMinute: cutoff, from: windowStart, to: nowSeconds)

        func fold(_ totals: AppUsageTotals, into id: Int32, share: Double) {
            var folded = merged[id] ?? AppUsageTotals()
            folded.merge(share < 1 ? totals.scaled(by: share) : totals)
            merged[id] = folded
        }

        if let boundary = ring.boundary, boundaryShare > 0 {
            covered += boundary.coveredSeconds * boundaryShare
            earliest = min(earliest, cutoff)
            for entry in boundary.entries {
                fold(entry.totals, into: entry.id, share: boundaryShare)
            }
        }

        if currentStamp >= cutoff, currentStamp <= nowStamp {
            let share = currentStamp == cutoff ? boundaryShare : 1
            if share > 0 {
                covered += currentCovered * share
                earliest = min(earliest, currentStamp)
                for (id, totals) in current {
                    fold(totals, into: id, share: share)
                }
            }
        }

        // Coverage can pass the window only where a clock stepped back and
        // some minutes were watched twice. Clamping the seconds alone would
        // leave the work of both passes over the seconds of one; scaling
        // both keeps every average what was measured.
        if covered > window, covered > 0 {
            let share = max(0, window) / covered
            merged = merged.mapValues { $0.scaled(by: share) }
            covered = max(0, window)
        }

        report.coveredSeconds = covered
        if earliest != .max {
            report.earliestData = Date(timeIntervalSince1970: max(
                Double(earliest) * Self.bucketWidth, windowStart))
        }
        report.rows = merged.map { id, totals in
            AppUsageRow(
                attribution: attributions[id] ?? AppAttribution(
                    key: "unknown:\(id)", displayName: "Unknown",
                    bundlePath: nil, executablePath: nil),
                totals: totals)
        }
        return report
    }

    private struct RingScanKey: Equatable {
        var window: TimeInterval
        var cutoff: Int64
        var nowStamp: Int64
        var currentStamp: Int64
        var flushGeneration: UInt64
    }

    private struct RingScan {
        /// The whole minutes inside the window.
        var merged: [Int32: AppUsageTotals] = [:]
        var covered: Double = 0
        var earliest = Int64.max
        /// The minute the window starts in, kept apart: how much of it
        /// counts depends on the second the question is asked, which the
        /// memo does not key on.
        var boundary: Bucket?
    }

    private var cachedRingScan: (key: RingScanKey, scan: RingScan)?

    /// How much of minute `stamp` lies inside `from...to`, by time. A minute
    /// still in progress counts only as far as `to`.
    private static func share(
        ofMinute stamp: Int64, from: TimeInterval, to: TimeInterval
    ) -> Double {
        let start = Double(stamp) * bucketWidth
        let end = min(start + bucketWidth, to)
        guard end > start else { return 0 }
        return min(1, max(0, (end - max(from, start)) / (end - start)))
    }

    private func scanRing(cutoff: Int64, nowStamp: Int64) -> RingScan {
        var scan = RingScan()
        // The active minute lives in `current`; revisited buckets are moved
        // there by record(), so the ring contains only other minutes.
        for bucket in buckets
        where bucket.stamp >= 0 && bucket.stamp != currentStamp {
            guard bucket.stamp > cutoff, bucket.stamp <= nowStamp else { continue }
            // Not capped at a minute: the work beside it is not, and a
            // minute a clock stepped back into really was watched for longer.
            scan.covered += bucket.coveredSeconds
            scan.earliest = min(scan.earliest, bucket.stamp)
            for entry in bucket.entries {
                var totals = scan.merged[entry.id] ?? AppUsageTotals()
                totals.merge(entry.totals)
                scan.merged[entry.id] = totals
            }
        }
        if cutoff >= 0, cutoff != currentStamp {
            let bucket = buckets[Int(cutoff % Int64(Self.bucketCount))]
            if bucket.stamp == cutoff, cutoff <= nowStamp { scan.boundary = bucket }
        }
        return scan
    }

    private func flushCurrent() {
        guard currentStamp >= 0 else { return }
        let index = Int(currentStamp % Int64(Self.bucketCount))
        let entries = current.map { Entry(id: $0.key, totals: $0.value) }
        buckets[index] = Bucket(
            stamp: currentStamp,
            coveredSeconds: currentCovered,
            entries: entries)
        flushGeneration &+= 1
        current.removeAll(keepingCapacity: true)
        currentCovered = 0
        pruneInternTablesIfNeeded()
    }

    /// Attribution keys carry full executable paths, so a workload that runs
    /// uniquely-pathed binaries all day — per-build test binaries, sandboxed
    /// toolchains — interns a new entry each time while the buckets that
    /// referenced it age out after a day. Swept only past a threshold no
    /// ordinary machine approaches, and only of ids no bucket references.
    private static let internPruneThreshold = 4096

    private func pruneInternTablesIfNeeded() {
        guard ids.count > Self.internPruneThreshold else { return }
        var live = Set<Int32>(minimumCapacity: ids.count)
        for bucket in buckets where bucket.stamp >= 0 {
            for entry in bucket.entries { live.insert(entry.id) }
        }
        for id in current.keys { live.insert(id) }
        attributions = attributions.filter { live.contains($0.key) }
        ids = ids.filter { live.contains($0.value) }
    }

    private func internID(for attribution: AppAttribution) -> Int32 {
        if let id = ids[attribution.key] { return id }
        let id = nextID
        nextID &+= 1
        ids[attribution.key] = id
        attributions[id] = attribution
        return id
    }
}

extension UInt64 {
    /// The counters here saturate rather than trap or wrap: one absurd reading
    /// upstream should pin a figure at the ceiling, not take the app down or
    /// lap back to a small, plausible-looking lie.
    public mutating func addSaturating(_ other: UInt64) {
        let (sum, overflow) = addingReportingOverflow(other)
        self = overflow ? .max : sum
    }

    /// `fraction` (0...1) of this value, rounded, and never more than the
    /// value itself — `Double(UInt64.max)` rounds up past it.
    fileprivate func share(_ fraction: Double) -> UInt64 {
        let scaled = (Double(self) * Swift.min(1, Swift.max(0, fraction))).rounded()
        return scaled >= Double(self) ? self : UInt64(scaled)
    }
}
