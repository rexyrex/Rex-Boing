import Foundation
import Combine
import SwiftUI
import AppKit

@MainActor
final class MetricsEngine: ObservableObject {
    @Published private(set) var snapshot = Snapshot()
    /// `snapshot` and history always advance together. Publishing both caused
    /// two ObservableObject invalidations for the entire dashboard per sample;
    /// publishing the snapshot after mutating this value gives views the same
    /// coherent state with one update pass.
    private(set) var history = MetricsHistory()
    /// The same series one bucket a minute for a day, for agents asking
    /// about this afternoon. Recorded beside `history`, from the same
    /// samples, and read by nothing on screen.
    private(set) var minuteHistory = MinuteHistory()
    @Published private(set) var hasReceivedFirstSample = false

    /// False while the newest tick was a resync, whose rates are blanked.
    /// What an agent asking for current readings waits out.
    private(set) var latestTickHasRates = false

    /// When detailed sampling last switched on, stamped on the sampler queue
    /// after the flag landed there. `nil` while nothing detailed is watching.
    /// For showing; whether a tick was detailed is `latestTickIsDetailed`.
    private(set) var detailedSamplingSince: Date?
    private var detailedGeneration = 0

    /// Ticks published since launch, and how many had been when detailed
    /// sampling last switched on: a tick counted past that mark was taken
    /// with the full sensor pass, sleep assertions and a live process table.
    /// Counted rather than compared by date, because a wall clock stepped
    /// back would date every later tick before the switch, and an agent
    /// waiting for a detailed sample would wait until the clock caught up.
    private var ticksPublished = 0
    private var detailedSinceTick: Int?

    /// Whether the newest tick was taken with detailed sampling on.
    var latestTickIsDetailed: Bool {
        detailedSinceTick.map { ticksPublished > $0 } ?? false
    }

    /// Ranked process tables kept over time, for the inspector.
    ///
    /// A `let` holding its own observable object rather than another
    /// `@Published` value: recording a table should not invalidate the
    /// dashboard's cards, none of which read it.
    let processHistory = ProcessHistory()

    /// How many things on screen want the process table sampled every tick.
    private var liveProcessConsumers = 0
    /// How many actual dashboard surfaces need the detailed sampler pass.
    private var dashboardConsumers = 0
    /// How many agents, over MCP, are holding readings fresh. They count as
    /// a dashboard and, unlike one, keep sampling going while the display
    /// sleeps: an agent can be asking from a session nobody is looking at.
    private var agentConsumers = 0
    private var displayAsleep = false

    private let queue = DispatchQueue(label: "com.rexyrex.Zoomies.sampler", qos: .utility)
    private let core = SnapshotSampler()
    private var timer: DispatchSourceTimer?
    private var samplingPaused = false
    private var configuredInterval: TimeInterval = RefreshRate.fast.rawValue
    private var cancellables = Set<AnyCancellable>()
    /// The apps the sampler's catalogue currently holds, so a change to the
    /// running set sends only what was added or removed.
    private var catalogued: [Int32: NSRunningApplication] = [:]
    private var runningApplications: NSKeyValueObservation?
    /// Whether any reading since launch has carried a CPU clock: a cluster that
    /// sat idle, or a tick taken with nothing on screen, has none to report,
    /// which is not a Mac without them.
    private(set) var hasSeenCPUClocks = false

    init() {
        configureRunningApplicationCatalogue()

        // `@Published` replays its current value on subscription, so this both
        // installs the observer and starts the first timer.
        Preferences.shared.$refreshInterval
            .removeDuplicates()
            .sink { [weak self] interval in
                // Combine delivers on whatever thread set the value. Prefs are
                // only written from the UI today, but `restart` mutates
                // MainActor state and nothing enforces that for a future
                // caller — hop when needed, stay synchronous when not (the
                // replay above is what arms the first timer during init).
                if Thread.isMainThread {
                    self?.restart(interval: interval)
                } else {
                    DispatchQueue.main.async { self?.restart(interval: interval) }
                }
            }
            .store(in: &cancellables)

        Preferences.shared.$readouts
            .map { $0.contains(.power) }
            .removeDuplicates()
            .sink { [weak self] visible in
                self?.queue.async { [core = self?.core] in
                    core?.menuPowerReadoutVisible = visible
                }
            }
            .store(in: &cancellables)
    }

    /// Resolves LaunchServices metadata once, then keeps it current from events.
    ///
    /// Reading `processIdentifier`, `localizedName` and `bundleIdentifier` from
    /// every `NSRunningApplication` during each process sample causes synchronous
    /// LaunchServices XPC. App launches and exits are rare; mirroring their small
    /// immutable descriptions to the sampler queue makes the common pass a plain
    /// dictionary lookup instead.
    private func configureRunningApplicationCatalogue() {
        let workspace = NSWorkspace.shared
        for application in workspace.runningApplications {
            catalogued[application.processIdentifier] = application
        }
        let catalogue = catalogued.mapValues(Self.metadata)
        queue.async { [core] in core.replaceRunningApplications(catalogue) }

        // Key-value observation of the running set, not the launch and
        // terminate notifications: those are posted only for apps with a Dock
        // presence (checked on macOS 27 — a background-only app produced
        // neither). The hundred-odd accessory and background-only apps —
        // widget hosts, Quick Look and AutoFill services — were never added
        // when they started or removed when they quit, so their names
        // depended on whether they predated the app, and a recycled pid
        // inherited a dead app's name and bundle identifier.
        //
        // Only what the change itself names is asked for its pid. AppKit
        // forgets those between turns of the run loop, so going through the
        // whole set again was a round trip to LaunchServices for each of a
        // hundred and fifty apps — up to a tenth of a second of the main
        // thread, every time a build started a compiler or a test ran.
        runningApplications = workspace.observe(
            \.runningApplications, options: [.new, .old]
        ) { [weak self] _, change in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.runningApplicationsChanged(change) }
            } else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.runningApplicationsChanged(change) }
                }
            }
        }
    }

    private func runningApplicationsChanged(
        _ change: NSKeyValueObservedChange<[NSRunningApplication]>
    ) {
        var removed: [Int32] = []
        var added: [Int32: NSRunningApplication] = [:]
        switch change.kind {
        case .insertion:
            for application in change.newValue ?? [] { added[application.processIdentifier] = application }
        case .removal:
            for application in change.oldValue ?? [] {
                let pid = application.processIdentifier
                // An app that no longer knows its pid is found by itself, and
                // a pid already handed on to another app stays that one's.
                if pid > 0, catalogued[pid] == application {
                    removed.append(pid)
                } else if let held = catalogued.first(where: { $0.value == application })?.key {
                    removed.append(held)
                }
            }
        default:
            var current: [Int32: NSRunningApplication] = [:]
            for application in NSWorkspace.shared.runningApplications {
                current[application.processIdentifier] = application
            }
            removed = catalogued.keys.filter { current[$0] == nil }
            added = current.filter { catalogued[$0.key] == nil }
        }
        guard !removed.isEmpty || !added.isEmpty else { return }
        for pid in removed { catalogued[pid] = nil }
        catalogued.merge(added) { _, new in new }
        let gone = removed
        let arrived = added.mapValues(Self.metadata)
        queue.async { [core] in
            for pid in gone { core.updateRunningApplication(pid: pid, metadata: nil) }
            for (pid, metadata) in arrived { core.updateRunningApplication(pid: pid, metadata: metadata) }
        }
    }

    private static func metadata(
        for application: NSRunningApplication
    ) -> RunningApplicationMetadata {
        RunningApplicationMetadata(
            localizedName: application.localizedName,
            bundleIdentifier: application.bundleIdentifier)
    }

    deinit {
        timer?.cancel()
    }

    /// Raises the process table to full sampling rate while something that
    /// reads it is on screen.
    ///
    /// A count rather than a flag, because the dashboard is no longer the only
    /// reader. The inspector opens *from* the dashboard, and the popover is
    /// transient — it closes the instant the window appears. A flag would drop
    /// sampling back to its six-second background cadence at exactly the moment
    /// a window devoted to per-process history had been opened, and the history
    /// would coarsen while the user watched it.
    ///
    /// Every call must be paired with `endLiveProcessSampling`.
    func beginLiveProcessSampling() {
        liveProcessConsumers += 1
        if liveProcessConsumers == 1 { setLiveProcessSampling(true) }
    }

    /// The dashboard needs both live processes and detailed non-process
    /// metrics. The process inspector uses only the former.
    func beginDashboardSampling() {
        dashboardConsumers += 1
        beginLiveProcessSampling()
        if dashboardConsumers == 1 { setDetailedMetricsVisible(true) }
    }

    func endDashboardSampling() {
        guard dashboardConsumers > 0 else { return }
        dashboardConsumers -= 1
        if dashboardConsumers == 0 { setDetailedMetricsVisible(false) }
        endLiveProcessSampling()
    }

    func endLiveProcessSampling() {
        guard liveProcessConsumers > 0 else { return }
        liveProcessConsumers -= 1
        if liveProcessConsumers == 0 { setLiveProcessSampling(false) }
    }

    private func setLiveProcessSampling(_ live: Bool) {
        queue.async { [core] in
            core.liveProcessSampling = live
            if live { core.forceProcessSample = true }
        }
    }

    /// Detailed sampling for an agent's lease: everything the dashboard gets,
    /// held through display sleep. Pair with `endAgentSampling`.
    func beginAgentSampling() {
        agentConsumers += 1
        beginDashboardSampling()
        if agentConsumers == 1 { applySamplingPause() }
    }

    func endAgentSampling() {
        guard agentConsumers > 0 else { return }
        agentConsumers -= 1
        endDashboardSampling()
        if agentConsumers == 0 { applySamplingPause() }
    }

    /// The cadence ticks are actually scheduled at.
    var samplingInterval: TimeInterval { max(0.25, min(10, configuredInterval)) }

    /// Whether the timer is stopped: the display is asleep and no agent is asking.
    var isSamplingPaused: Bool { samplingPaused }

    private func setDetailedMetricsVisible(_ visible: Bool) {
        detailedGeneration += 1
        let generation = detailedGeneration
        if !visible {
            detailedSamplingSince = nil
            detailedSinceTick = nil
        }
        queue.async { [core, weak self] in
            core.detailedMetricsVisible = visible
            guard visible else { return }
            // Dated here, behind the flag on the same serial queue, so no
            // tick that started before the flag counts as detailed.
            self?.noteDetailedSampling(since: Date(), generation: generation)
        }
    }

    /// Called from the sampler queue, in order with the ticks it publishes:
    /// every tick that started before the flag landed has been counted by
    /// the time this runs on main, and none taken after it has.
    nonisolated private func noteDetailedSampling(since: Date, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.detailedGeneration == generation else { return }
                self.detailedSamplingSince = since
                self.detailedSinceTick = self.ticksPublished
            }
        }
    }

    /// Forces the next tick to treat its window as broken and re-prime every
    /// baseline. Called on system wake: on Apple silicon the uptime clock
    /// keeps advancing through sleep, so a sleep shorter than the gap ceiling
    /// looks like an ordinary window to clock arithmetic — the notification
    /// is the only reliable signal that the interval spans one.
    func noteSystemWake() {
        queue.async { [core] in core.forceResync = true }
    }

    /// Stops all telemetry wakeups while the display is asleep, unless an
    /// agent is holding readings fresh. Counter-based samplers re-prime
    /// themselves on the resync tick after wake.
    func setSamplingPaused(_ paused: Bool) {
        displayAsleep = paused
        applySamplingPause()
    }

    private func applySamplingPause() {
        let paused = displayAsleep && agentConsumers == 0
        guard samplingPaused != paused else { return }
        samplingPaused = paused
        if paused {
            timer?.cancel()
            timer = nil
        } else {
            // Display sleep can be shorter than the gap ceiling and need not
            // involve system sleep. Always reject the unobserved window, and
            // queue this before the resumed timer or any process-only refresh.
            noteSystemWake()
            restart(interval: configuredInterval)
        }
    }

    /// Which apps did how much work over the trailing `window`, from the
    /// usage ledger. Resolved on the sampler queue — the ledger is confined
    /// there — with the completion delivered on main. Responses come back in
    /// request order, so a caller re-querying on every fresh sample can just
    /// keep the latest.
    func appUsage(
        over window: TimeInterval,
        completion: @escaping @MainActor @Sendable (AppUsageReport) -> Void
    ) {
        queue.async { [core] in
            let report = core.usageLedger.report(window: window)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(report) }
            }
        }
    }

    /// Refreshes the process table out of band, used when the dashboard opens.
    /// Rate-based metrics keep the cadence they are already on.
    func refreshNow() {
        queue.async { [core, weak self] in
            core.forceProcessSample = true
            guard let snapshot = core.refreshProcesses() else { return }
            self?.publish(snapshot, recordHistory: false, fromTick: false)
        }
    }

    private func restart(interval: TimeInterval) {
        configuredInterval = interval
        timer?.cancel()
        timer = nil

        guard !samplingPaused else { return }

        let clamped = max(0.25, min(10, interval))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Give longer cadences more room to coalesce with the system's other
        // wakeups. The rates use their measured elapsed time, so this improves
        // idle efficiency without biasing any reading.
        let leewayMilliseconds = Int(min(250, max(50, clamped * 100)))
        timer.schedule(
            deadline: .now() + 0.05,
            repeating: clamped,
            leeway: .milliseconds(leewayMilliseconds))
        timer.setEventHandler { [core, weak self] in
            let (snapshot, isResync) = core.tick(refreshInterval: clamped)
            // A resync sample carries no usable rates; recording it would plant
            // a false zero in every throughput and power graph.
            self?.publish(snapshot, recordHistory: !isResync, fromTick: true)
        }
        timer.resume()
        self.timer = timer
    }

    /// Called from the sampler queue; hops to main to touch published state.
    ///
    /// `DispatchQueue.main` rather than an unstructured `Task { @MainActor }`,
    /// because concurrently created tasks carry no ordering guarantee between
    /// them: two samples enqueued a second apart could be applied in the wrong
    /// order, which puts a backwards step in every history buffer. A serial
    /// queue delivers in the order it was handed the work.
    nonisolated private func publish(_ snapshot: Snapshot, recordHistory: Bool, fromTick: Bool) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if recordHistory {
                    self.history.record(snapshot)
                    self.minuteHistory.record(snapshot)
                }
                // A process-only refresh re-publishes the last tick's rates,
                // so only a tick says whether they are usable.
                if fromTick {
                    self.latestTickHasRates = recordHistory
                    self.ticksPublished += 1
                }
                self.snapshot = snapshot
                if snapshot.cpu.performanceClockMHz != nil || snapshot.cpu.efficiencyClockMHz != nil {
                    self.hasSeenCPUClocks = true
                }
                // Recorded unconditionally, unlike the graph series. Those are
                // rates over the tick's window, which a resync invalidates; the
                // process table carries its own timestamp and its own window,
                // and the store decides for itself whether both are usable.
                // Skipping it here would also lose the out-of-band refresh the
                // dashboard triggers when it opens, which is the freshest table
                // there is.
                self.processHistory.record(snapshot)
                if !self.hasReceivedFirstSample { self.hasReceivedFirstSample = true }
            }
        }
    }
}
