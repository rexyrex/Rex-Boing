import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject private var preferences: Preferences
    /// Only handed on to the Monitor window and the About tab. A plain
    /// reference, so that nothing in these forms is re-evaluated by a sample.
    let engine: MetricsEngine
    /// Whether the window can be seen at all — see `SettingsVisibility`.
    @ObservedObject var visibility: SettingsVisibility

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            menuBarTab
                .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
            AboutTab(engine: engine)
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 520, height: 560)
        .onAppear { preferences.synchronizeLaunchAtLogin() }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification
        )) { _ in
            preferences.synchronizeLaunchAtLogin()
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section {
                Picker("Refresh rate", selection: $preferences.refreshInterval) {
                    ForEach(RefreshRate.allCases) { rate in
                        Text(rate.label).tag(rate.rawValue)
                    }
                }
                Text("Faster sampling reacts sooner but wakes the CPU more often.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Temperature", selection: $preferences.temperatureUnit) {
                    ForEach(TemperatureUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                .pickerStyle(.segmented)

                Stepper(
                    "Processes per list: \(preferences.processRowCount)",
                    value: $preferences.processRowCount, in: 3...12)
            }

            Section("Monitor window") {
                Toggle("Open when Rex Boing starts", isOn: $preferences.openMonitorAtLaunch)
                Toggle("Keep on top of other windows", isOn: $preferences.monitorFloats)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Every reading at once, in a window that stays open. Also under the rex's right-click menu, and what opening Rex Boing again shows.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Open Monitor") {
                        MonitorWindowController.shared.show(engine: engine)
                    }
                    .controlSize(.small)
                }
            }

            Section("AI agents") {
                Toggle("Let AI agents read this Mac's readings", isOn: $preferences.mcpEnabled)
                Text("Agents such as Claude Code, Codex, Antigravity and Claude Desktop can ask Rex Boing over MCP for its readings, top processes and recent history: read-only, on this Mac, and nothing runs until an agent asks. Register it with the command for yours, or add it to Antigravity's or Claude Desktop's list.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if preferences.mcpEnabled {
                    RegistrationCommand(agent: "Claude Code", command: MCPIdentity.claudeCodeCommand)
                    RegistrationCommand(agent: "Codex", command: MCPIdentity.codexCommand)
                    ConfigFileRegistration(host: .antigravity, server: MCPIdentity.antigravityServer)
                    ConfigFileRegistration(host: .claudeDesktop, server: MCPIdentity.antigravityServer)
                }
            }

            Section("Updates") {
                Toggle("Check for new versions", isOn: $preferences.checkForUpdates)
                UpdateStatusRow(enabled: preferences.checkForUpdates)
                Text("Once a day Rex Boing asks GitHub for its latest release — the app's only network request, which carries nothing about this Mac — and says so here, in the dashboard and in the rex's right-click menu when a newer one is out.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Launch at login", isOn: $preferences.launchAtLogin)
                if preferences.launchAtLoginRequiresApproval {
                    // Registered but switched off in System Settings: the
                    // toggle above cannot turn it back on, and left to snap
                    // off silently it read as broken.
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Switched off in System Settings. It can only be turned back on there, under General › Login Items.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("Open Login Items…") { LoginItem.openSystemSettings() }
                            .controlSize(.small)
                    }
                } else if let failure = preferences.launchAtLoginFailure {
                    Text("macOS didn't allow it: \(failure)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Menu bar

    private var menuBarTab: some View {
        Form {
            Section("Visualizer") {
                Toggle("Show visualizer", isOn: $preferences.showVisualizer)

                animationGallery
                    .disabled(!preferences.showVisualizer)

                Picker("Animation", selection: $preferences.animation) {
                    ForEach(AnimationQuality.allCases) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!preferences.showVisualizer)

                Text("\(preferences.visualizer.detail) Its pace tracks total CPU usage. \(preferences.animation.detail)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Section("Readouts") {
                Text("Pick what appears beside the visualizer. Enabled readouts are listed in the order they are drawn, left to right.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                // Enabled readouts float to the top in their drawing order, so
                // the list is a direct picture of the menu bar rather than a
                // fixed catalogue you have to mentally reorder.
                ForEach(orderedReadouts) { readout in
                    let isOn = preferences.readouts.contains(readout)
                    HStack(spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { isOn },
                            set: { _ in preferences.toggle(readout) }
                        )) {
                            Label(readout.label, systemImage: readout.symbol)
                        }

                        if isOn {
                            reorderButton(readout, by: -1, symbol: "chevron.up", help: "Move left")
                            reorderButton(readout, by: 1, symbol: "chevron.down", help: "Move right")
                        }
                    }
                }
            }

            Section {
                Picker("Character colour", selection: $preferences.rexColor) {
                    ForEach(RexColor.allCases) { color in
                        Text(color.label).tag(color)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(preferences.monochromeMenuBar)
                Text(preferences.monochromeMenuBar
                     ? "Monochrome keeps the character in the menu bar's own colour at every load."
                     : "Where the character starts while the Mac has room. Either way it turns orange past 70% CPU and red at 100%. White follows the menu bar: black on a light one.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Monochrome", isOn: $preferences.monochromeMenuBar)
                Text("Keeps the menu bar's own label colour throughout: no colour ramp on the character, no warning tints on hot or saturated readouts.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var animationGallery: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                TimelineView(.animation(minimumInterval: 1.0 / Self.previewFrameRate, paused: !previewMoves)) { timeline in
                    Canvas { context, size in
                        let time = previewMoves
                            ? (timeline.date.timeIntervalSinceReferenceDate - Self.previewEpoch) * previewPace
                            : Visualizer.restingTime
                        context.withCGContext { cg in
                            cg.translateBy(x: 0, y: size.height)
                            cg.scaleBy(x: 1, y: -1)
                            // In the menu bar's own colour for this load:
                            // green at rest, or the label colour for White →
                            // Red and for Monochrome.
                            let ink = preferences.monochromeMenuBar || preferences.rexColor == .white
                                ? NSColor.labelColor : LoadInk.rest
                            preferences.visualizer.draw(in: cg, rect: CGRect(origin: .zero, size: size),
                                                        time: time, load: 0.45, color: ink)
                        }
                    }
                    .frame(width: 72, height: 44)
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(preferences.visualizer.name).font(.headline)
                    Text("Preview at 45% CPU · \(Visualizer.allCases.count) animations")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Visualizer.allCases) { visual in
                    let selected = preferences.visualizer == visual
                    Button {
                        preferences.visualizer = visual
                    } label: {
                        VStack(spacing: 4) {
                            Image(nsImage: VisualizerIcon.image(for: visual))
                                .resizable().frame(width: 36, height: 22)
                            Text(visual.name).font(.system(size: 11, weight: selected ? .semibold : .regular))
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                        .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .help(visual.detail)
                    .accessibilityLabel(visual.name)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A hidden tab's timeline does not run, but one in a window that is
    /// minimised or covered draws at its full rate for nobody, so the window's
    /// own visibility is part of this.
    private var previewMoves: Bool {
        preferences.showVisualizer && preferences.animation != .off && !reduceMotion
            && visibility.isVisible
    }

    /// The preview's own frame rate. Thirty, not fifteen: the preview clock
    /// ran at half the menu bar's Smooth ceiling, and at the mid-range load
    /// it previews every character was already past the pace fifteen frames
    /// can show — a strobing preview of an animation that does not strobe.
    private static let previewFrameRate = 30.0

    /// Clock origin for the preview, so the timeline's seconds-since-2001
    /// are not fed straight into the trigonometry at full magnitude.
    private static let previewEpoch = Date().timeIntervalSinceReferenceDate

    /// The pace the menu bar would run at the preview's load and this
    /// quality setting, clamped the way the status item clamps it — so the
    /// preview shows the speed the setting actually buys, and never a pace
    /// its own frame rate would alias.
    private var previewPace: Double {
        let desired = preferences.visualizer.rate(
            forLoad: 0.45, speedFactor: preferences.animation.paceFactor)
        return min(desired, Self.previewFrameRate / Visualizer.minimumFramesPerCycle)
    }

    private var orderedReadouts: [MenuBarReadout] {
        preferences.readouts
            + MenuBarReadout.allCases.filter { !preferences.readouts.contains($0) }
    }

    private func reorderButton(
        _ readout: MenuBarReadout, by offset: Int, symbol: String, help: String
    ) -> some View {
        Button {
            preferences.move(readout, by: offset)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: 16, height: 14)
        }
        .buttonStyle(.borderless)
        .disabled(!preferences.canMove(readout, by: offset))
        .help(help)
        .accessibilityLabel("\(help): \(readout.label)")
    }

}

/// One agent's registration command, built from this copy's real executable
/// path, so what is copied is exactly what that agent should run.
private struct RegistrationCommand: View {
    let agent: String
    let command: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(agent)
                Spacer(minLength: 4)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                }
                .controlSize(.small)
            }
            Text(command)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// The entry for an agent that has no command to add a server with, only a
/// file it reads when it starts: Antigravity and Claude Desktop. The entry is
/// shown to copy, and Add puts it in that agent's file for the person,
/// keeping everything else there. The file is only read to show where it
/// stands, and written only by that button.
private struct ConfigFileRegistration: View {
    /// One such agent: its name, its file, and where it lists its servers.
    struct Host {
        var name: String
        var displayPath: String
        var fileURL: URL
        var listedUnder: String

        static var antigravity: Host {
            Host(name: "Antigravity", displayPath: AntigravityConfig.displayPath,
                 fileURL: AntigravityConfig.fileURL, listedUnder: "Plugins › Installed › MCP Servers")
        }

        static var claudeDesktop: Host {
            Host(name: "Claude Desktop", displayPath: ClaudeDesktopConfig.displayPath,
                 fileURL: ClaudeDesktopConfig.fileURL, listedUnder: "Settings › Developer")
        }
    }

    let host: Host
    let server: AntigravityConfig.Server
    @State private var state: AntigravityConfig.State = .missing
    @State private var lastAction: Action?
    @State private var copied = false

    private enum Action: Equatable {
        case copied
        case added
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(host.name)
                Spacer(minLength: 4)
                Button(addTitle) { add() }
                    .controlSize(.small)
                    .disabled(!canAdd)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(server.snippet, forType: .string)
                    copied = true
                    lastAction = .copied
                }
                .controlSize(.small)
            }
            Text(server.snippet)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: refresh)
        // The file may have been changed elsewhere meanwhile: by the agent
        // itself, or by hand.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private var path: String { host.displayPath }
    private var restart: String {
        "\(host.name) reads the file only when it starts, so restart it; the server then shows under \(host.listedUnder)."
    }

    private var addTitle: String {
        switch state {
        case .added: return "Added"
        case .elsewhere: return "Update"
        case .missing, .unreadable: return "Add to \(host.name)"
        }
    }

    private var canAdd: Bool {
        switch state {
        case .missing, .elsewhere: return true
        case .added, .unreadable: return false
        }
    }

    private var message: String {
        if case .failed(let reason) = lastAction {
            return "Couldn't write \(path): \(reason). Copy the entry and paste it in yourself."
        }
        switch state {
        case .unreadable(let failure):
            return "\(path) \(failure), so Rex Boing leaves it as it is. Copy the entry and paste it in yourself."
        case .added:
            return lastAction == .added
                ? "Added to \(path). Restart \(host.name) to pick it up; it then shows under \(host.listedUnder)."
                : "Already in \(path). If \(host.name) doesn't list \(server.name) under \(host.listedUnder), restart it."
        case _ where lastAction == .copied:
            return "Copied. Paste it into \(path), inside mcpServers if other servers are there. \(restart)"
        case .elsewhere(let command):
            return "\(path) has \(server.name) running \(command). Update points it at this copy and keeps everything else in the file."
        case .missing:
            return "\(host.name) has no command for this. Add to \(host.name) puts the entry in \(path) and keeps everything else there; or copy it in yourself. \(restart)"
        }
    }

    private func refresh() {
        state = AntigravityConfig.state(of: server, at: host.fileURL)
    }

    private func add() {
        do {
            try AntigravityConfig.add(server, at: host.fileURL)
            lastAction = .added
        } catch {
            lastAction = .failed("\(error)")
        }
        refresh()
    }
}

// MARK: - About

/// Where the update check stands, with the one button that fits it: download
/// a newer release, or ask again now. Observes the check alone, so the forms
/// around it are not re-evaluated when it answers.
private struct UpdateStatusRow: View {
    let enabled: Bool
    @ObservedObject private var check = UpdateCheck.shared

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(message)
                .font(.system(size: 10))
                .foregroundStyle(check.available != nil && enabled ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if enabled, check.available != nil {
                Button("Download…") { check.openReleasePage() }
                    .controlSize(.small)
            } else {
                Button("Check Now") { check.checkNow() }
                    .controlSize(.small)
                    .disabled(!enabled || check.status == .checking)
            }
        }
    }

    private var message: String {
        guard enabled else { return "Off: Rex Boing makes no network requests at all." }
        let current = check.currentVersion
        if let release = check.available {
            return "Rex Boing \(release.version) is available. You have \(current)."
        }
        switch check.status {
        case .off, .idle: return "Not checked yet."
        case .checking: return "Checking…"
        case .failed(let reason): return "Couldn't check: \(reason). It tries again within the hour."
        case .checked:
            guard let date = check.lastChecked else { return "\(current) is the newest version." }
            let when = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
            return "\(current) is the newest version. Checked \(when)."
        }
    }
}

/// The one tab that reads the engine. Held by the whole `SettingsView`, an
/// observation of it re-evaluated every tab — the forms, the character
/// gallery, the preview — once per sample, for the sake of the capability
/// line here. Even kept to this tab it re-ran the tab every sample to arrive
/// at the same line, so the line is worked out from each sample as it lands
/// and the tab redrawn only when the line changes.
private struct AboutTab: View {
    let engine: MetricsEngine
    @State private var capabilities: String

    init(engine: MetricsEngine) {
        self.engine = engine
        _capabilities = State(initialValue: Self.capabilities(of: engine.snapshot))
    }

    var body: some View {
        VStack(spacing: 12) {
            Spacer()

            // The app's own icon — drawn from the same rex code as the menu
            // bar — rather than a stand-in symbol.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)

            Text("Rex Boing")
                .font(.system(size: 20, weight: .semibold))

            Text("Version \(version)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            Text(capabilities)
                .font(.system(size: 10.5))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 30)
                .padding(.top, 4)
                .textSelection(.enabled)

            Spacer()

            HStack(spacing: 10) {
                // Which sources resolved is the first thing worth knowing when
                // a reading is missing, so it is one click to hand over rather
                // than something to transcribe from a settings pane.
                Button("Copy Diagnostics") { copyDiagnostics() }
                Button("Quit Rex Boing") { NSApp.terminate(nil) }
            }
            .padding(.bottom, 16)
        }
        .onReceive(engine.$snapshot) { snapshot in
            let line = Self.capabilities(of: snapshot)
            if line != capabilities { capabilities = line }
        }
    }

    private func copyDiagnostics() {
        let host = engine.snapshot.host
        let text = """
            Rex Boing \(version)
            \(host.modelName) (\(host.modelIdentifier)) · macOS \(host.osVersion)
            \(host.chipName) · \(host.physicalCores)P/\(host.logicalCores)L cores · \(Format.bytes(host.memoryBytes))
            \(capabilities)
            """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    /// Every source that has reported since launch.
    ///
    /// A source that resolved once is one this Mac has, and the line should
    /// not lose it to a sample that happened to blank it: a wake or a launch
    /// clears the clocks and the SoC's power rails until they are next
    /// measured, and for those seconds the tab said this Mac reported neither.
    @MainActor private static var reported: Set<String> = []

    /// Which optional data sources actually resolved on this machine — useful
    /// when a reading is missing and you want to know whether that is a bug or
    /// simply unsupported hardware.
    @MainActor
    private static func capabilities(of snapshot: Snapshot) -> String {
        var available: [String] = []
        var missing: [String] = []

        func record(_ name: String, _ ok: Bool) {
            if ok { reported.insert(name) }
            if reported.contains(name) { available.append(name) } else { missing.append(name) }
        }

        record("GPU utilisation", snapshot.gpu.available)
        record("Temperature sensors", !snapshot.thermal.sensors.isEmpty)
        record("Fans", !snapshot.thermal.fans.isEmpty)
        record("Power", snapshot.power.hasAny)
        record("CPU clocks", snapshot.cpu.performanceClockMHz != nil)
        record("Per-process GPU", snapshot.processes.gpuAttributionAvailable)
        record("Battery", snapshot.battery.present)

        var text = "Available: " + (available.isEmpty ? "—" : available.joined(separator: ", "))
        if !missing.isEmpty {
            text += "\nNot reported by this Mac: " + missing.joined(separator: ", ")
        }
        return text
    }
}

// MARK: - Visualizer icons

/// The animation gallery icons: a still frame of each visualiser, drawn by the
/// very code that draws the menu bar, so the row shows the thing it selects
/// rather than an SF Symbol standing in for it. Because it shares
/// `Visualizer.draw`, it can never drift from what the bar shows.
///
@MainActor
enum VisualizerIcon {
    /// Use the same proportions as the menu bar.
    private static let size = Visualizer.canvasSize

    /// The pose is the same still every visualiser rests in, at a mid-range
    /// load — enough amplitude to show the motion's character.
    private static var cache: [Visualizer: NSImage] = [:]
    private static var menuCache: [Visualizer: NSImage] = [:]

    static func image(for visual: Visualizer) -> NSImage {
        if let cached = cache[visual] { return cached }
        let image = make(visual, size: size)
        cache[visual] = image
        return image
    }

    /// The same still at menu-row height, for the status item's Character
    /// submenu. A separate image rather than a resized one: `NSImage.size`
    /// is shared state, and the gallery scales the full-size one itself.
    static func menuImage(for visual: Visualizer) -> NSImage {
        if let cached = menuCache[visual] { return cached }
        let image = make(visual, size: NSSize(width: 26, height: 16))
        menuCache[visual] = image
        return image
    }

    private static func make(_ visual: Visualizer, size: NSSize) -> NSImage {
        // Drawn in plain black and marked as a template: only the alpha
        // matters, and the menu tints it to match the row — including the
        // punched-out eye, which stays a hole whatever the tint.
        let image = NSImage(size: size, flipped: false) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            visual.draw(
                in: cg, rect: rect,
                time: Visualizer.restingTime, load: 0.45, color: .black)
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Hosts the settings window. An accessory app has no main window, so this is
/// created on demand and kept alive between openings.
///
/// The window is reused; its SwiftUI content is not. The About tab reads the
/// live snapshot, so a hosting view left in a closed-but-retained window would
/// keep observing the engine and re-evaluating once per sample for the rest of
/// the app's life. Content is built on show and released on close.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private let visibility = SettingsVisibility()
    private var displays: DisplaySleepWatch?

    override init() {
        super.init()
        displays = DisplaySleepWatch { [weak self] in self?.updateVisibility() }
    }

    func show(engine: MetricsEngine) {
        NSApp.activate(ignoringOtherApps: true)
        // Ordered in this turn; the occlusion notification saying so comes
        // later, and the preview should not open on a still frame waiting.
        visibility.isVisible = true

        if let window {
            if window.contentViewController == nil {
                window.contentViewController = makeContent(engine: engine)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(contentViewController: makeContent(engine: engine))
        window.title = "Rex Boing Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)

        self.window = window
    }

    private func makeContent(engine: MetricsEngine) -> NSViewController {
        NSHostingController(
            rootView: SettingsView(engine: engine, visibility: visibility)
                .environmentObject(Preferences.shared))
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateVisibility()
    }

    private func updateVisibility() {
        guard let window else { return }
        let visible = window.occlusionState.contains(.visible) && displays?.isAsleep != true
        if visibility.isVisible != visible { visibility.isVisible = visible }
    }
}

/// Whether the settings window can be seen: on screen, not minimised, covered
/// or on another Space, with the displays awake. The character preview runs
/// only then — a SwiftUI timeline keeps drawing at its full rate in a window
/// nobody can see, and a settings window is easily left behind the others.
@MainActor
final class SettingsVisibility: ObservableObject {
    @Published var isVisible = true
}
