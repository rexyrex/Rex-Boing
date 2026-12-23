import Foundation
import IOKit

/// Power draw and DVFS clock residency via `IOReport`.
///
/// This is how `powermetrics` gets its numbers, except `powermetrics` needs
/// root and IOReport does not. The framework ships inside the dyld shared
/// cache with no headers, so the handful of entry points used here are bound
/// at runtime. If any of them is missing the sampler disables itself and the
/// dashboard hides the power and clock rows.
final class IOReportSampler {
    private typealias CopyChannelsFn = @convention(c)
        (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias MergeChannelsFn = @convention(c)
        (CFMutableDictionary?, CFMutableDictionary?, CFTypeRef?) -> Void
    private typealias CreateSubscriptionFn = @convention(c)
        (UnsafeMutableRawPointer?, CFMutableDictionary?,
         UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?)
        -> Unmanaged<CFTypeRef>?
    private typealias CreateSamplesFn = @convention(c)
        (CFTypeRef?, CFMutableDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDeltaFn = @convention(c)
        (CFDictionary?, CFDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IterateFn = @convention(c)
        (CFDictionary?, @convention(block) (CFDictionary) -> Int32) -> Void
    private typealias ChannelStringFn = @convention(c) (CFDictionary?) -> Unmanaged<CFString>?
    private typealias StateCountFn = @convention(c) (CFDictionary?) -> Int32
    private typealias StateNameFn = @convention(c) (CFDictionary?, Int32) -> Unmanaged<CFString>?
    private typealias StateResidencyFn = @convention(c) (CFDictionary?, Int32) -> Int64
    private typealias SimpleValueFn = @convention(c) (CFDictionary?, Int32) -> Int64

    private let copyChannels: CopyChannelsFn
    private let mergeChannels: MergeChannelsFn
    private let createSamples: CreateSamplesFn
    private let createSamplesDelta: CreateSamplesDeltaFn
    private let iterate: IterateFn
    private let channelName: ChannelStringFn
    private let channelGroup: ChannelStringFn
    private let channelSubGroup: ChannelStringFn
    private let channelUnit: ChannelStringFn
    private let stateCount: StateCountFn
    private let stateName: StateNameFn
    private let stateResidency: StateResidencyFn
    private let simpleValue: SimpleValueFn

    private let subscription: CFTypeRef
    private let subscribedChannels: CFMutableDictionary
    /// Baseline for the GPU residency deltas. Energy keeps its own running
    /// totals in the meters below, because its window is not the sampling
    /// window — see `EnergyMeter`.
    private var previousSample: CFDictionary?

    /// The CPU clusters' DVFS residency, subscribed on its own. Reading the
    /// `CPU Stats` group costs the kernel the same however few of its
    /// channels are asked for — about 10 ms of CPU per read on an M5 Ultra —
    /// so where it is that dear it is read only while a clock is on screen
    /// (`clocksOnEveryPass` false), rather than on every background power
    /// pass for a history nobody may look at.
    private var clockFeed: Feed?
    private let clocksOnEveryPass: Bool
    /// Which cluster each tier letter (`E`, `M`, `P`) feeds.
    private let clusterRoles: [Character: Cluster]

    /// The power-management processors' live CPU power histograms — read only
    /// while the CPU's energy counters have no figure (see `HistogramPower`).
    private var histogramFeed: Feed?
    private var histogramPower = HistogramPower()
    /// Each histogram's bin midpoints, by channel name: the bins never change.
    private var histogramMidpoints: [String: [Double]] = [:]

    /// One meter per SoC block. Each turns the block's cumulative counter
    /// into watts over the span between two *publications* of it, which is
    /// the only span the energy is actually known over.
    private var cpuMeter = EnergyMeter()
    private var gpuMeter = EnergyMeter()
    private var aneMeter = EnergyMeter()
    private var dramMeter = EnergyMeter()
    /// Set by the engine across a sleep or clock step: the next pass only
    /// re-primes every meter, publishing nothing that spans the gap.
    private var needsRebaseline = false

    /// Mach absolute time to seconds, for the drivers' publication stamps.
    private static let secondsPerMachTick: Double = {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else {
            return 1e-9
        }
        return Double(timebase.numer) / Double(timebase.denom) / 1e9
    }()

    /// DVFS frequency tables, in MHz, indexed by performance state.
    private let efficiencyStates: [Double]
    private let performanceStates: [Double]
    private let gpuStates: [Double]

    struct Reading {
        var power = PowerMetrics()
        var efficiencyClockMHz: Double?
        var performanceClockMHz: Double?
        var gpuClockMHz: Double?
    }

    init?() {
        guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY) else { return nil }

        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        guard
            let copyChannels = symbol("IOReportCopyChannelsInGroup", as: CopyChannelsFn.self),
            let mergeChannels = symbol("IOReportMergeChannels", as: MergeChannelsFn.self),
            let createSubscription = symbol("IOReportCreateSubscription", as: CreateSubscriptionFn.self),
            let createSamples = symbol("IOReportCreateSamples", as: CreateSamplesFn.self),
            let createSamplesDelta = symbol("IOReportCreateSamplesDelta", as: CreateSamplesDeltaFn.self),
            let iterate = symbol("IOReportIterate", as: IterateFn.self),
            let channelName = symbol("IOReportChannelGetChannelName", as: ChannelStringFn.self),
            let channelGroup = symbol("IOReportChannelGetGroup", as: ChannelStringFn.self),
            let channelSubGroup = symbol("IOReportChannelGetSubGroup", as: ChannelStringFn.self),
            let channelUnit = symbol("IOReportChannelGetUnitLabel", as: ChannelStringFn.self),
            let stateCount = symbol("IOReportStateGetCount", as: StateCountFn.self),
            let stateName = symbol("IOReportStateGetNameForIndex", as: StateNameFn.self),
            let stateResidency = symbol("IOReportStateGetResidency", as: StateResidencyFn.self),
            let simpleValue = symbol("IOReportSimpleGetIntegerValue", as: SimpleValueFn.self)
        else { return nil }

        let tables = Self.frequencyTables()
        let gpuStates = tables["voltage-states9"] ?? []

        // Energy for the power readout, the GPU's states for its clock. The
        // CPU's states and the PMP histograms are subscribed separately below,
        // because each is read on a schedule of its own.
        let requested: [(String, String?)] = [
            ("Energy Model", nil),
            ("GPU Stats", "GPU Performance States"),
        ]

        var merged: CFMutableDictionary?
        for (group, subgroup) in requested {
            guard let channels = copyChannels(
                group as CFString, subgroup as CFString?, 0, 0, 0)?.takeRetainedValue()
            else { continue }
            if group == "Energy Model" {
                Self.pruneEnergyChannels(channels, name: channelName)
            }
            if group == "GPU Stats", gpuStates.isEmpty { continue }
            if let existing = merged {
                mergeChannels(existing, channels, nil)
            } else {
                merged = channels
            }
        }

        guard let desired = merged else { return nil }

        func subscribe(_ channels: CFMutableDictionary) -> Feed? {
            var subscribed: Unmanaged<CFMutableDictionary>?
            guard let subscription = createSubscription(nil, channels, &subscribed, 0, nil)?
                .takeRetainedValue(),
                let subscribedChannels = subscribed?.takeRetainedValue()
            else { return nil }
            return Feed(subscription: subscription, channels: subscribedChannels)
        }
        func read(_ feed: Feed) -> CFDictionary? {
            createSamples(feed.subscription, feed.channels, nil)?.takeRetainedValue()
        }

        guard let main = subscribe(desired) else { return nil }
        let subscription = main.subscription
        let subscribedChannels = main.channels

        // The PMP histograms sit in every power-management processor's
        // `Energy` subgroup — `PMP0` and `PMP1` on an M5 Ultra, one per die.
        // A nil group finds them all in one pass of the registry.
        var histogramFeed: Feed?
        if let channels = copyChannels(nil, "Energy" as CFString, 0, 0, 0)?.takeRetainedValue(),
           Self.keepHistogramChannels(channels, name: channelName, group: channelGroup),
           var feed = subscribe(channels) {
            feed.baseline = read(feed).map { ($0, ProcessInfo.processInfo.systemUptime) }
            histogramFeed = feed
        }

        // A clock needs a frequency table for its cluster, and which table
        // that is can only be told from the states a sample reports.
        var clockFeed: Feed?
        var clocksOnEveryPass = false
        var clusterRoles: [Character: Cluster] = [:]
        var efficiencyStates: [Double] = []
        var performanceStates: [Double] = []
        if let channels = copyChannels(
            "CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0)?
            .takeRetainedValue(),
           let names = ((channels as NSDictionary)["IOReportChannels"] as? [CFDictionary])?
            .map({ (channelName($0)?.takeUnretainedValue() as String?) ?? "" }),
           case let roles = Self.clusterRoles(tiers: Set(names.compactMap(Self.clusterTier))),
           !roles.isEmpty,
           var feed = subscribe(channels),
           read(feed) != nil {
            // The first read primes the kernel's side; the second is timed.
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            if let sample = read(feed) {
                let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- started) / 1e9
                var stateCounts: [Cluster: Int] = [:]
                iterate(sample) { channel in
                    let name = (channelName(channel)?.takeUnretainedValue() as String?) ?? ""
                    guard let role = Self.clusterTier(ofChannel: name).flatMap({ roles[$0] })
                    else { return 0 }
                    let count = min(Int(stateCount(channel)), 256)
                    let active = (0..<max(count, 0)).filter { index in
                        let state = (stateName(channel, Int32(index))?.takeUnretainedValue()
                            as String?) ?? ""
                        return !Self.isIdleState(state)
                    }.count
                    stateCounts[role] = max(stateCounts[role] ?? 0, active)
                    return 0
                }
                // The long-standing keys where a chip has them; otherwise the
                // one CPU table as long as the cluster's list of states.
                efficiencyStates = tables["voltage-states1-sram"]
                    ?? stateCounts[.efficiency].flatMap { Self.table(forStateCount: $0, in: tables) }
                    ?? []
                performanceStates = tables["voltage-states5-sram"]
                    ?? stateCounts[.performance].flatMap { Self.table(forStateCount: $0, in: tables) }
                    ?? []
                if !efficiencyStates.isEmpty || !performanceStates.isEmpty {
                    feed.baseline = (sample, ProcessInfo.processInfo.systemUptime)
                    clockFeed = feed
                    clocksOnEveryPass = cost < Self.cheapClockRead
                    clusterRoles = roles
                }
            }
        }

        self.copyChannels = copyChannels
        self.mergeChannels = mergeChannels
        self.createSamples = createSamples
        self.createSamplesDelta = createSamplesDelta
        self.iterate = iterate
        self.channelName = channelName
        self.channelGroup = channelGroup
        self.channelSubGroup = channelSubGroup
        self.channelUnit = channelUnit
        self.stateCount = stateCount
        self.stateName = stateName
        self.stateResidency = stateResidency
        self.simpleValue = simpleValue
        self.subscription = subscription
        self.subscribedChannels = subscribedChannels
        self.histogramFeed = histogramFeed
        self.clockFeed = clockFeed
        self.clocksOnEveryPass = clocksOnEveryPass
        self.clusterRoles = clusterRoles

        self.efficiencyStates = efficiencyStates
        self.performanceStates = performanceStates
        self.gpuStates = gpuStates

        // Prime both baselines so the first real sample is meaningful.
        if let first = createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue() {
            previousSample = first
            observeEnergy(in: first, at: ProcessInfo.processInfo.systemUptime, rebase: false)
        }
    }

    /// A `CPU Stats` read costing less CPU than this is cheap enough to take on
    /// every power pass, as it always was on the chips before the M5 Ultra.
    private static let cheapClockRead: TimeInterval = 0.002

    /// A subscription read on a schedule of its own, with the sample its next
    /// delta is taken against.
    private struct Feed {
        let subscription: CFTypeRef
        let channels: CFMutableDictionary
        var baseline: (sample: CFDictionary, time: TimeInterval)?
    }

    /// Reads a feed and returns what changed since its baseline, which this
    /// read then replaces. Nothing where there is no baseline, or where it is
    /// so old the delta would describe minutes ago rather than now — as after
    /// a dashboard reopens on a feed that is read only while it is open.
    private func advance(
        _ feed: inout Feed, maximumAge: TimeInterval
    ) -> (delta: CFDictionary, span: TimeInterval)? {
        guard let current = createSamples(feed.subscription, feed.channels, nil)?
            .takeRetainedValue()
        else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        defer { feed.baseline = (current, now) }
        guard let base = feed.baseline,
              case let span = now - base.time, span > 0, span <= maximumAge,
              let delta = createSamplesDelta(base.sample, current, nil)?.takeRetainedValue()
        else { return nil }
        return (delta, span)
    }

    /// How old a feed's baseline may be for its delta to stand for the pass
    /// that reads it.
    private static func maximumFeedAge(interval: TimeInterval) -> TimeInterval {
        max(3 * interval, 6)
    }

    // MARK: - Sampling

    /// Called across a sleep or a clock step. Energy is metered between
    /// publications rather than between samples, so a meter left alone would
    /// happily divide joules that straddle the gap by a span that includes it.
    func rebaseline() {
        needsRebaseline = true
    }

    /// Whether a pass here is dear, and worth taking less often while nothing
    /// is on screen: the M5 Ultra's feeds are many times the size of the chips'
    /// before it.
    var isCostly: Bool { clockFeed != nil && !clocksOnEveryPass }

    /// Takes a baseline for the CPU clocks, for a dashboard that is opening.
    /// Where reading them is dear they are read only while one is open, so the
    /// last baseline is as old as the last one, and the first pass would have
    /// nothing to measure from: no clocks until the second.
    func primeClocks() {
        guard isCostly, var feed = clockFeed else { return }
        guard let sample = createSamples(feed.subscription, feed.channels, nil)?.takeRetainedValue()
        else { return }
        feed.baseline = (sample, ProcessInfo.processInfo.systemUptime)
        clockFeed = feed
    }

    /// One power pass. `clocks` says whether a CPU clock is on screen; where
    /// reading the clusters' states is dear, it is the only time they are read.
    func sample(interval: TimeInterval, clocks wantsClocks: Bool = true) -> Reading {
        var reading = Reading()

        guard interval > 0,
              let current = createSamples(subscription, subscribedChannels, nil)?
                .takeRetainedValue()
        else { return reading }

        let previous = previousSample
        previousSample = current

        let rebase = needsRebaseline
        needsRebaseline = false
        if rebase {
            histogramFeed?.baseline = nil
            clockFeed?.baseline = nil
        }
        let maximumAge = Self.maximumFeedAge(interval: interval)

        observeEnergy(in: current, at: ProcessInfo.processInfo.systemUptime, rebase: rebase)
        // The SoC's own energy counter is exact over the span it covers, so it
        // leads wherever it publishes; the PMP histograms are read only while
        // it does not — on macOS 27 that can be for hours at a time.
        reading.power.cpuWatts = cpuMeter.watts ?? histogramCPUWatts(maximumAge: maximumAge)
        reading.power.gpuWatts = gpuMeter.watts
        // An idle Neural Engine is power-gated and genuinely reads zero; a
        // "0.00 W" tile for a block nothing is using is noise, not news.
        reading.power.aneWatts = aneMeter.watts.flatMap { $0 > 0 ? $0 : nil }
        // The package is a sum, and a sum with its largest term missing is
        // not a smaller package — it is a different number wearing the
        // label. Where the CPU's counters are not publishing (see
        // `EnergyMeter`), the GPU alone used to be reported as the SoC.
        if let cpu = reading.power.cpuWatts {
            reading.power.packageWatts = cpu + (gpuMeter.watts ?? 0)
                + (aneMeter.watts ?? 0) + (dramMeter.watts ?? 0)
        }

        if wantsClocks || clocksOnEveryPass {
            readClocks(into: &reading, maximumAge: maximumAge)
        }

        guard let previous,
              let delta = createSamplesDelta(previous, current, nil)?.takeRetainedValue()
        else { return reading }

        var gpuAccumulator = ResidencyAccumulator(states: gpuStates)
        iterate(delta) { [self] channel in
            // This group also carries temperature and power-zone channels
            // whose state layout is unrelated to the DVFS table.
            guard (channelGroup(channel)?.takeUnretainedValue() as String?) == "GPU Stats",
                  (channelSubGroup(channel)?.takeUnretainedValue() as String?)
                    == "GPU Performance States"
            else { return 0 }
            accumulate(channel, into: &gpuAccumulator)
            return 0
        }
        reading.gpuClockMHz = gpuAccumulator.averageMHz

        return reading
    }

    /// Each CPU cluster's clock while running, from the residency its cores
    /// reported since the clock feed was last read.
    private func readClocks(into reading: inout Reading, maximumAge: TimeInterval) {
        guard var feed = clockFeed else { return }
        defer { clockFeed = feed }
        guard let (delta, _) = advance(&feed, maximumAge: maximumAge) else { return }

        var efficiencyAccumulator = ResidencyAccumulator(states: efficiencyStates)
        var performanceAccumulator = ResidencyAccumulator(states: performanceStates)
        iterate(delta) { [self] channel in
            let name = (channelName(channel)?.takeUnretainedValue() as String?) ?? ""
            switch Self.clusterTier(ofChannel: name).flatMap({ clusterRoles[$0] }) {
            case .efficiency?: accumulate(channel, into: &efficiencyAccumulator)
            case .performance?: accumulate(channel, into: &performanceAccumulator)
            case nil: break
            }
            return 0
        }
        reading.efficiencyClockMHz = efficiencyAccumulator.averageMHz
        reading.performanceClockMHz = performanceAccumulator.averageMHz
    }

    /// CPU power from the PMP histograms since they were last read, or `nil`
    /// where they are missing, unreadable or not yet trusted.
    private func histogramCPUWatts(maximumAge: TimeInterval) -> Double? {
        guard var feed = histogramFeed else { return nil }
        defer { histogramFeed = feed }
        guard let (delta, span) = advance(&feed, maximumAge: maximumAge) else { return nil }

        var channels: [HistogramPower.Channel] = []
        var readable = true
        iterate(delta) { [self] channel in
            let name = (channelName(channel)?.takeUnretainedValue() as String?) ?? ""
            guard let midpoints = midpoints(of: channel, named: name) else {
                readable = false
                return 0
            }
            var bins = HistogramPower.Channel()
            for (index, midpoint) in midpoints.enumerated() {
                let count = Double(max(0, stateResidency(channel, Int32(index))))
                bins.samples += count
                bins.wattSamples += count * midpoint
            }
            channels.append(bins)
            return 0
        }
        // A sum missing one cluster is not a smaller CPU; it is no CPU figure.
        guard readable else { return nil }
        return histogramPower.watts(channels, span: span)
    }

    private func midpoints(of channel: CFDictionary, named name: String) -> [Double]? {
        if let known = histogramMidpoints[name] { return known }
        let count = Int(stateCount(channel))
        guard count > 0, count <= 256 else { return nil }
        let names = (0..<count).map {
            (stateName(channel, Int32($0))?.takeUnretainedValue() as String?) ?? ""
        }
        guard let midpoints = HistogramPower.midpoints(stateNames: names) else { return nil }
        histogramMidpoints[name] = midpoints
        return midpoints
    }

    /// Reads every energy counter's running total and publication stamp out
    /// of a raw sample and feeds the meters.
    ///
    /// Totals, not the delta dictionary: a meter's window runs from one
    /// publication of its block to the next, which on current systems spans
    /// several samples, so it has to hold its own baseline.
    private func observeEnergy(in sample: CFDictionary, at now: TimeInterval, rebase: Bool) {
        var totals = EnergyTotals()
        iterate(sample) { [self] channel in
            guard (channelGroup(channel)?.takeUnretainedValue() as String?) == "Energy Model"
            else { return 0 }
            let name = (channelName(channel)?.takeUnretainedValue() as String?) ?? ""
            let kind = Self.channelKind(of: name)
            guard kind != .ignored else { return 0 }
            let unit = (channelUnit(channel)?.takeUnretainedValue() as String?) ?? "mJ"
            let raw = simpleValue(channel, 0)
            totals.add(
                EnergyMeter.Reading(
                    joules: Self.joules(raw, unit: unit),
                    stamp: publicationStamp(of: channel, value: raw, now: now)),
                to: kind)
            return 0
        }

        for (meter, observed) in [
            (\IOReportSampler.cpuMeter, totals.cpu),
            (\IOReportSampler.gpuMeter, totals.gpu),
            (\IOReportSampler.aneMeter, totals.ane),
            (\IOReportSampler.dramMeter, totals.dram),
        ] {
            if rebase {
                self[keyPath: meter].rebaseline(to: observed, at: now)
            } else {
                self[keyPath: meter].observe(observed, at: now)
            }
        }
    }

    /// When the driver last published this channel, in seconds on the uptime
    /// clock — or `nil` where that cannot be read with confidence.
    ///
    /// The time lives in the channel's raw element: a 64-byte record whose
    /// word at offset 24 is the publication's mach timestamp and whose word
    /// at offset 32 is the counter itself. The layout is private, so it is
    /// checked on every read: the counter word must be exactly the value
    /// IOReport's own accessor returns, and the stamp must be a real time no
    /// later than now. Anything else and the meter falls back to timing
    /// publications by when it noticed them.
    private func publicationStamp(
        of channel: CFDictionary, value: Int64, now: TimeInterval
    ) -> Double? {
        guard let pointer = CFDictionaryGetValue(
            channel, Unmanaged.passUnretained(rawElementsKey).toOpaque())
        else { return nil }
        let object = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
        guard CFGetTypeID(object) == CFDataGetTypeID() else { return nil }
        let data = unsafeDowncast(object, to: CFData.self)
        guard CFDataGetLength(data) >= 40, let bytes = CFDataGetBytePtr(data) else { return nil }
        let raw = UnsafeRawPointer(bytes)
        guard raw.loadUnaligned(fromByteOffset: 32, as: Int64.self) == value else { return nil }
        let stamp = raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
        let seconds = Double(stamp) * Self.secondsPerMachTick
        guard stamp > 0, seconds <= now + 1 else { return nil }
        return seconds
    }

    /// Held as instance state for the same reason `GPUSampler` holds its
    /// keys: a `CFString` is immutable in fact but not `Sendable` in type.
    private let rawElementsKey = "RawElements" as CFString

    // MARK: - Energy channels

    /// Which level of the Energy Model tree a channel sits at.
    ///
    /// The group is a *hierarchy*, not a list. An M1 Pro publishes, all
    /// describing the same joules:
    ///
    ///     PACC0_CPU3   per core
    ///     PACC0_CPU    per cluster
    ///     CPU Energy   whole unit
    ///     PCPUDTL0e    per DVFS state, per cluster
    ///
    /// Adding up everything whose name contains "CPU" therefore counts the
    /// same energy three or four times over — measured at 3.6× the true figure
    /// on an M1 Pro, and 2.1× for the GPU. Only the whole-unit roll-up is
    /// counted, with the cluster level kept as a fallback for chips that do not
    /// publish one.
    enum ChannelKind {
        case cpuUnit, cpuCluster
        case gpuUnit, gpuRail
        case aneUnit, aneRail
        case dramUnit, dramRail
        case ignored
    }

    /// Each level of the tree, summed across its channels.
    private struct EnergyTotals {
        var cpuUnit: EnergyMeter.Reading?, cpuCluster: EnergyMeter.Reading?
        var gpuUnit: EnergyMeter.Reading?, gpuRail: EnergyMeter.Reading?
        var aneUnit: EnergyMeter.Reading?, aneRail: EnergyMeter.Reading?
        var dramUnit: EnergyMeter.Reading?, dramRail: EnergyMeter.Reading?

        /// Prefer the roll-up the platform publishes; fall back a level down.
        /// Chosen by whether the channel *exists*, not by whether it moved:
        /// counters now publish in batches, and a level picked afresh by
        /// "which one advanced this time" would switch between two levels'
        /// running totals and meter the difference between them.
        var cpu: EnergyMeter.Reading? { cpuUnit ?? cpuCluster }
        var gpu: EnergyMeter.Reading? { gpuUnit ?? gpuRail }
        var ane: EnergyMeter.Reading? { aneUnit ?? aneRail }
        var dram: EnergyMeter.Reading? { dramUnit ?? dramRail }

        mutating func add(_ reading: EnergyMeter.Reading, to kind: ChannelKind) {
            switch kind {
            case .cpuUnit: cpuUnit = cpuUnit.map { $0 + reading } ?? reading
            case .cpuCluster: cpuCluster = cpuCluster.map { $0 + reading } ?? reading
            case .gpuUnit: gpuUnit = gpuUnit.map { $0 + reading } ?? reading
            case .gpuRail: gpuRail = gpuRail.map { $0 + reading } ?? reading
            case .aneUnit: aneUnit = aneUnit.map { $0 + reading } ?? reading
            case .aneRail: aneRail = aneRail.map { $0 + reading } ?? reading
            case .dramUnit: dramUnit = dramUnit.map { $0 + reading } ?? reading
            case .dramRail: dramRail = dramRail.map { $0 + reading } ?? reading
            case .ignored: break
            }
        }
    }

    /// Cuts the Energy Model subscription down to the channels `channelKind`
    /// actually counts.
    ///
    /// The group is 162 channels on an M1 Pro and several hundred on the
    /// larger chips — per core, per DVFS state, per SRAM bank — of which this
    /// sampler reads eight. Every one subscribed is copied out of the kernel
    /// on each sample and walked by the iterator; subscribing only the eight
    /// took a power sample from 2.0 ms to 1.3 ms. A group whose names match
    /// nothing is left whole, so an unfamiliar chip degrades to the old cost
    /// rather than to no power readout.
    private static func pruneEnergyChannels(
        _ channels: CFMutableDictionary, name: ChannelStringFn
    ) {
        let dictionary = channels as NSMutableDictionary
        guard let all = dictionary["IOReportChannels"] as? [CFDictionary] else { return }
        let kept = NSMutableArray()
        for channel in all {
            let channelName = (name(channel)?.takeUnretainedValue() as String?) ?? ""
            if channelKind(of: channelName) != .ignored { kept.add(channel) }
        }
        guard kept.count > 0 else { return }
        // Mutable, because merging the stats groups appends to this array.
        dictionary["IOReportChannels"] = kept
    }

    /// Cuts a list of `Energy` subgroup channels down to the PMP histograms of
    /// CPU clusters — `MACC0`, `PACC1 SRAM`, … (`ACC` is a CPU cluster in
    /// Apple's naming, its first letter the tier) — leaving out the GPU's
    /// `AGX` ones, whose energy has its own live counter. `false` where none
    /// is left.
    private static func keepHistogramChannels(
        _ channels: CFMutableDictionary, name: ChannelStringFn, group: ChannelStringFn
    ) -> Bool {
        let dictionary = channels as NSMutableDictionary
        guard let all = dictionary["IOReportChannels"] as? [CFDictionary] else { return false }
        let kept = NSMutableArray()
        for channel in all {
            guard ((group(channel)?.takeUnretainedValue() as String?) ?? "").hasPrefix("PMP"),
                  isCPUHistogram((name(channel)?.takeUnretainedValue() as String?) ?? "")
            else { continue }
            kept.add(channel)
        }
        guard kept.count > 0 else { return false }
        dictionary["IOReportChannels"] = kept
        return true
    }

    /// `EACC`, `MACC0`, `PACC1 SRAM`: a tier letter, `ACC`, an optional
    /// index, and optionally the cluster's SRAM rail.
    static func isCPUHistogram(_ name: String) -> Bool {
        var base = Substring(name.uppercased())
        if base.hasSuffix(" SRAM") { base = base.dropLast(5) }
        guard let tier = base.first, "EMP".contains(tier),
              base.dropFirst().hasPrefix("ACC")
        else { return false }
        return base.dropFirst(4).allSatisfy(\.isNumber)
    }

    /// Multi-die chips publish each die's tree under a `DIE_<n>_` prefix
    /// (`DIE_0_CPU Energy`), with per-die rails such as `ANE0_1` beside it,
    /// and none of those is counted: on an M5 Ultra every one of them sits
    /// behind the same kernel collection as the `CPU Stats` group — about
    /// 10 ms of CPU per read, against 0.2 ms for `GPU Energy` alone — and on
    /// macOS 27 they publish hours apart, so no span they give is one
    /// `EnergyMeter` would publish. The CPU's figure there comes from the PMP
    /// histograms instead (`HistogramPower`).
    static func channelKind(of name: String) -> ChannelKind {
        let upper = name.uppercased()

        // Apple's whole-unit roll-ups are the ones suffixed " Energy".
        switch upper {
        case "CPU ENERGY": return .cpuUnit
        case "GPU ENERGY": return .gpuUnit
        case "ANE ENERGY": return .aneUnit
        case "DRAM ENERGY": return .dramUnit
        default: break
        }

        // Named rails, one per functional block: `GPU0`, `ANE0`, `DRAM0`.
        if let rail = railKind(upper) { return rail }

        // Cluster roll-ups end in `_CPU` — `EACC_CPU`, `PACC0_CPU`. Per-core
        // channels end in a digit (`PACC0_CPU3`) and so do not match, which is
        // exactly the distinction that matters here.
        if upper.hasSuffix("_CPU") { return .cpuCluster }

        return .ignored
    }

    /// `GPU0`, `ANE0`, `DRAM0` — a block name followed only by its instance
    /// index, or by nothing at all. Deliberately strict, so `GPU SRAM0`,
    /// `PCPUDTL0e` and the per-die `ANE0_1` do not match.
    private static func railKind(_ upper: String) -> ChannelKind? {
        for (prefix, kind) in [
            ("GPU", ChannelKind.gpuRail), ("ANE", .aneRail), ("DRAM", .dramRail),
        ] {
            guard upper.hasPrefix(prefix) else { continue }
            let suffix = upper.dropFirst(prefix.count)
            if suffix.allSatisfy(\.isNumber) { return kind }
        }
        return nil
    }

    /// `DIE_1_PCPU` → `PCPU`; a name without a die prefix is returned whole.
    static func withoutDiePrefix(_ upper: String) -> Substring {
        guard upper.hasPrefix("DIE_") else { return Substring(upper) }
        let rest = upper.dropFirst(4)
        let digits = rest.prefix(while: \.isNumber)
        guard !digits.isEmpty, rest.dropFirst(digits.count).first == "_" else {
            return Substring(upper)
        }
        return rest.dropFirst(digits.count + 1)
    }

    // MARK: - Residency

    enum Cluster { case efficiency, performance }

    /// The tier a CPU performance-state channel belongs to — `E`, `M` or `P`,
    /// its leading letter once any die prefix is set aside: `ECPU0` and
    /// `PCPU` through M4, `DIE_0_MCPU0_CPU3` on an M5 Ultra.
    static func clusterTier(ofChannel name: String) -> Character? {
        guard let first = withoutDiePrefix(name.uppercased()).first,
              "EMP".contains(first)
        else { return nil }
        return first
    }

    /// Which cluster each tier present feeds: of several, the lowest is the
    /// efficiency cluster and the highest the performance cluster — `E` and
    /// `P` through M4, `M` and `P` on the M5 Ultra — the same rule `Sysctl`
    /// applies to core kinds. A lone `E` or `P` keeps its own meaning.
    static func clusterRoles(tiers: Set<Character>) -> [Character: Cluster] {
        let present = "EMP".filter(tiers.contains)
        guard let lowest = present.first, let highest = present.last else { return [:] }
        if lowest != highest { return [lowest: .efficiency, highest: .performance] }
        switch lowest {
        case "E": return ["E": .efficiency]
        case "P": return ["P": .performance]
        default: return [:]
        }
    }

    /// Bucket names that are not a DVFS state: the idle and power-down
    /// entries the residency arrays lead with.
    static func isIdleState(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper.contains("IDLE") || upper.contains("OFF") || upper.contains("DOWN")
    }

    /// The DVFS table for a cluster reporting `stateCount` running states, on
    /// a chip without the long-standing key for it: the one CPU table (an
    /// `-sram` table reaching past 2 GHz, which no GPU table does) with
    /// exactly that many entries. Where several have that length they must
    /// agree — this M5 Ultra publishes the same one twice — or none is used.
    static func table(forStateCount stateCount: Int, in tables: [String: [Double]]) -> [Double]? {
        guard stateCount > 0 else { return nil }
        let candidates = tables.filter { key, table in
            key.hasSuffix("-sram") && table.count == stateCount
                && (table.last ?? 0) >= 2_000 && zip(table, table.dropFirst()).allSatisfy { $0 < $1 }
        }.map(\.value)
        guard let first = candidates.first, candidates.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// Weighted mean of the DVFS frequency table over the interval, ignoring
    /// idle/off states so the number reads as "clock while actually running"
    /// rather than being dragged to zero by idle time.
    private struct ResidencyAccumulator {
        let states: [Double]
        var weighted: Double = 0
        var total: Double = 0

        var averageMHz: Double? {
            guard !states.isEmpty, total > 0 else { return nil }
            return weighted / total
        }
    }

    private func accumulate(_ channel: CFDictionary, into accumulator: inout ResidencyAccumulator) {
        guard !accumulator.states.isEmpty else { return }
        let count = Int(stateCount(channel))
        // Private APIs deserve a hard structural bound: a corrupt or changed
        // state count must not turn one telemetry tick into an enormous loop.
        guard count > 0, count <= 256 else { return }

        // The residency array leads with idle/off buckets and then holds one
        // bucket per DVFS state — but it is padded out to a fixed width, so the
        // trailing buckets are meaningless. The GPU channel, for instance,
        // reports 16 buckets for a 6-entry frequency table.
        //
        // Mapping by ordinal among the non-idle buckets is therefore the only
        // alignment that holds for both the CPU clusters and the GPU.
        var ordinal = 0
        for index in 0..<count {
            let name = (stateName(channel, Int32(index))?.takeUnretainedValue() as String?) ?? ""
            if Self.isIdleState(name) { continue }
            defer { ordinal += 1 }
            guard ordinal < accumulator.states.count else { break }

            let residency = Double(stateResidency(channel, Int32(index)))
            guard residency > 0 else { continue }
            accumulator.weighted += residency * accumulator.states[ordinal]
            accumulator.total += residency
        }
    }

    // MARK: - Static helpers

    private static func joules(_ raw: Int64, unit: String) -> Double {
        let value = Double(max(0, raw))
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "mJ": return value / 1_000
        case "uJ", "µJ", "μJ": return value / 1_000_000
        case "nJ": return value / 1_000_000_000
        case "J": return value
        default: return value / 1_000
        }
    }

    /// Every DVFS table in the power-manager node of the device tree, in MHz,
    /// by key (`voltage-states5-sram`, …). Entries are `(frequency, voltage)`
    /// pairs of 32-bit words; zero frequencies are left out, and so are
    /// tables with nothing else in them.
    private static func frequencyTables() -> [String: [Double]] {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr")
        guard entry != 0 else { return [:] }
        defer { IOObjectRelease(entry) }

        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(
            entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
            let all = properties?.takeRetainedValue() as? [String: Any]
        else { return [:] }

        var tables: [String: [Double]] = [:]
        for (key, value) in all where key.hasPrefix("voltage-states") {
            guard let data = value as? Data, data.count >= 8 else { continue }
            var frequencies: [Double] = []
            data.withUnsafeBytes { buffer in
                for index in 0..<(buffer.count / 8) {
                    let raw = buffer.loadUnaligned(fromByteOffset: index * 8, as: UInt32.self)
                    guard raw > 0 else { continue }
                    frequencies.append(normalizeToMHz(Double(raw)))
                }
            }
            if !frequencies.isEmpty { tables[key] = frequencies }
        }
        return tables
    }

    /// Tables are published in Hz on some chips and kHz on others.
    private static func normalizeToMHz(_ value: Double) -> Double {
        if value > 1_000_000_0 { return value / 1_000_000 }
        if value > 1_000_0 { return value / 1_000 }
        return value
    }
}

// MARK: - Energy metering

/// Watts for one SoC block, from a cumulative energy counter that is not
/// updated when it is read.
///
/// IOReport's energy counters used to advance on every read, so energy over
/// the sample window divided by the window was the power. On macOS 27 they
/// are *published*: the driver folds the accrued energy into the counter on
/// its own schedule and stamps it. On an M5 Max the mJ channels are reported
/// to publish every ~2.1 s, so a one-second reader sees 0, 36, 0, 33 W —
/// the true figure never once. On the M1 Pro this was written on, the CPU,
/// ANE and DRAM counters went more than ten minutes between publications,
/// while GPU energy kept publishing several times a second. Dividing by the sample window turned all of that into
/// either a blank or a multiple of the truth.
///
/// So a meter measures from one publication to the next: the energy added
/// between them over the time between their stamps. Between publications it
/// holds the last figure — that is the most recent thing actually known —
/// and it lets go after `holdLimit`, or declines to publish at all when the
/// span is so long that the average would describe minutes ago rather than
/// now. A pure value type, so the checks can drive it with a synthetic
/// timeline.
struct EnergyMeter {
    /// One observation: the block's running total and, where the driver's
    /// stamp could be read, when that total was published.
    struct Reading {
        var joules: Double
        /// Seconds on the uptime clock; `nil` when unavailable.
        var stamp: Double?

        /// Two channels of one block, summed. The later stamp stands for
        /// both, since they publish together; one without a stamp makes the
        /// sum unstamped.
        static func + (lhs: Reading, rhs: Reading) -> Reading {
            let stamp: Double? = lhs.stamp.flatMap { left in rhs.stamp.map { max(left, $0) } }
            return Reading(joules: lhs.joules + rhs.joules, stamp: stamp)
        }
    }

    /// A reading averaged over more than this describes the past, not the
    /// present, and is withheld — the same plausibility ceiling every rate
    /// sampler in the engine uses.
    static let maximumSpan: TimeInterval = 30
    /// How long a figure is held after its publication before the block is
    /// treated as having stopped reporting.
    static let holdLimit: TimeInterval = 10
    /// Publications closer together than this are folded into the next span
    /// rather than divided by a sliver of time.
    static let minimumSpan: TimeInterval = 0.05

    /// The current figure, if one is known.
    var watts: Double? { held?.watts }

    private var baseline: (joules: Double, time: Double)?
    private var lastObserved: Reading?
    private var held: (watts: Double, observedAt: Double)?
    /// Cleared, for good, the first time the counter advances without its
    /// stamp moving — proof that whatever sits where the stamp should be is
    /// not a publication time on this system. Publications are then timed by
    /// when they were noticed, which is exact wherever counters update on
    /// every read and approximate where they are batched.
    private(set) var trustsStamps = true

    /// Feeds one observation. `nil` means the block reported nothing this
    /// pass: its held figure only ages.
    mutating func observe(_ reading: Reading?, at now: TimeInterval) {
        guard let reading else {
            expireIfStale(at: now)
            return
        }
        guard let base = baseline, let last = lastObserved else {
            rebaseline(to: reading, at: now)
            return
        }
        // A counter that went backwards was reset — a driver reload. Nothing
        // spanning the reset is meaningful.
        guard reading.joules >= base.joules, reading.joules >= last.joules else {
            rebaseline(to: reading, at: now)
            return
        }

        let advanced = reading.joules > last.joules
        let wasTrusting = trustsStamps
        if trustsStamps, advanced, let stamp = reading.stamp, stamp == last.stamp {
            trustsStamps = false
        }
        if trustsStamps, let stamp = reading.stamp, let lastStamp = last.stamp, stamp < lastStamp {
            trustsStamps = false
        }
        // The baseline was dated by the very word just found not to be a
        // publication time. A span measured from it to `now` mixes that value
        // with the uptime clock, so start over from this observation instead.
        if wasTrusting, !trustsStamps {
            rebaseline(to: reading, at: now)
            return
        }

        let published: Bool
        let publishedAt: Double
        if trustsStamps, let stamp = reading.stamp, let lastStamp = last.stamp {
            published = stamp != lastStamp
            publishedAt = stamp
        } else {
            published = advanced
            publishedAt = now
        }
        lastObserved = reading

        guard published else {
            expireIfStale(at: now)
            return
        }
        let span = publishedAt - base.time
        guard span >= Self.minimumSpan else { return }
        let joules = reading.joules - base.joules
        held = span <= Self.maximumSpan ? (joules / span, now) : nil
        baseline = (reading.joules, publishedAt)
    }

    /// Starts over from this observation, forgetting any figure held.
    mutating func rebaseline(to reading: Reading?, at now: TimeInterval) {
        held = nil
        guard let reading else {
            baseline = nil
            lastObserved = nil
            return
        }
        let time = trustsStamps ? (reading.stamp ?? now) : now
        baseline = (reading.joules, time)
        lastObserved = reading
    }

    private mutating func expireIfStale(at now: TimeInterval) {
        if let held, now - held.observedAt > Self.holdLimit { self.held = nil }
    }
}

// MARK: - PMP power histograms

/// CPU watts from the power-management processors' live power histograms.
///
/// On macOS 27 the CPU's energy counters can go hours between publications —
/// on an M5 Ultra they were not seen to move once in seven minutes of
/// watching — so `EnergyMeter` has nothing to give. Each power-management
/// processor (one per die) also keeps a histogram per CPU cluster and per
/// cluster SRAM rail, in the `Energy` subgroup of its `PMP<n>` group: it
/// samples the cluster's power at a fixed rate and counts each sample into a
/// bin. A bin is named for its upper edge (`2W`, `4W`, …, or `0.250W` for
/// the finer SRAM rails) and the first starts at zero.
///
/// Two things were measured on the M5 Ultra before trusting it:
/// - It samples 4,394.5 times a second (72 MHz / 16,384) while a block is
///   powered, and not at all while the block is gated. So the mean of the
///   samples is the power *while on*; the power over the span is their sum
///   divided by the samples a fully powered block would have taken.
/// - Read that way with bin midpoints, the GPU's histogram matched the GPU's
///   own live energy counter within 1–2% from under 1 W to 65 W, and the
///   CPU clusters matched the kernel's per-process energy accounting within
///   the share it cannot see (other users' processes).
///
/// The rate is not published anywhere, so it is not taken on trust: no figure
/// is given until some block has been seen sampling at it for a whole span.
/// A chip whose histograms count at another rate never confirms it, and
/// shows no CPU power rather than a wrong one.
struct HistogramPower {
    struct Channel {
        var samples: Double = 0
        /// Each sample's bin midpoint, summed: watt-samples.
        var wattSamples: Double = 0
    }

    static let samplesPerSecond = 72_000_000.0 / 16_384
    static let rateTolerance = 0.03

    private(set) var rateConfirmed = false

    /// The CPU's power over `span` seconds, from every cluster histogram's
    /// counts over that span.
    mutating func watts(_ channels: [Channel], span: TimeInterval) -> Double? {
        guard span >= 0.2, !channels.isEmpty else { return nil }
        let expected = Self.samplesPerSecond * span
        let fullest = (channels.map(\.samples).max() ?? 0) / expected
        if abs(fullest - 1) <= Self.rateTolerance { rateConfirmed = true }
        // More samples than the rate allows: the span was mismeasured, or this
        // is not the rate. Either way the figure would be inflated.
        guard rateConfirmed, fullest <= 1 + 3 * Self.rateTolerance else { return nil }
        return channels.reduce(0) { $0 + $1.wattSamples } / expected
    }

    /// Each bin's midpoint, from the histogram's state names. `nil` unless
    /// every name is a wattage and the edges rise.
    static func midpoints(stateNames: [String]) -> [Double]? {
        var lower = 0.0
        var midpoints: [Double] = []
        for name in stateNames {
            let label = name.trimmingCharacters(in: .whitespaces)
            guard label.hasSuffix("W"), let upper = Double(label.dropLast()),
                  upper.isFinite, upper > lower
            else { return nil }
            midpoints.append((lower + upper) / 2)
            lower = upper
        }
        return midpoints.isEmpty ? nil : midpoints
    }
}
