import SwiftUI
import AppKit

// MARK: - Graph inspection

/// What a graph does when it is clicked.
///
/// Carried in the environment rather than passed down through the cards. The
/// cards take their data by value precisely so they do not observe anything,
/// and threading a closure through all seven of them to reach a control that
/// lives in the eighth would undo that for no gain. Absent — outside the
/// dashboard — the graphs are inert, which is the right default for a trace
/// with nothing behind it.
public struct InspectGraphAction: Sendable {
    public init(handler: (@MainActor @Sendable (ProcessMetric, Date) -> Void)?) {
        self.handler = handler
    }

    public var handler: (@MainActor @Sendable (ProcessMetric, Date) -> Void)?

    public var isAvailable: Bool { handler != nil }

    @MainActor
    public func callAsFunction(_ metric: ProcessMetric, at date: Date) {
        handler?(metric, date)
    }
}

private struct InspectGraphKey: EnvironmentKey {
    public static let defaultValue = InspectGraphAction(handler: nil)
}

extension EnvironmentValues {
    public var inspectGraph: InspectGraphAction {
        get { self[InspectGraphKey.self] }
        set { self[InspectGraphKey.self] = newValue }
    }
}

/// What the cards call the machine they describe: "Mac" in Rex Boing, and
/// whatever fits in Rex Boing Remote, where it may be a Linux box or a PC.
private struct MachineNounKey: EnvironmentKey {
    public static let defaultValue = "Mac"
}

extension EnvironmentValues {
    public var machineNoun: String {
        get { self[MachineNounKey.self] }
        set { self[MachineNounKey.self] = newValue }
    }
}

// MARK: - Graph span

/// How many of the newest samples a graph plots. The history keeps
/// `MetricsHistory.capacity` of them; the popover shows the last minute and a
/// half, and a window can ask for more.
private struct GraphSpanKey: EnvironmentKey {
    public static let defaultValue = MetricsHistory.compactSpan
}

extension EnvironmentValues {
    public var graphSpan: Int {
        get { self[GraphSpanKey.self] }
        set { self[GraphSpanKey.self] = newValue }
    }
}

// MARK: - Sparkline

/// Filled history graph. Values are normalised against either a caller-supplied
/// ceiling (for percentages) or the window's own peak (for open-ended series
/// like throughput, where an absolute scale would flatten everything).
///
/// The area under the trace is filled, and filled well: a fill that fades away
/// to nothing at the baseline is a line graph with extra steps, whose shape the
/// eye has to follow along a one-point stroke. At this size — a couple of
/// hundred points wide, forty tall, on a card the user glances at — the shape is
/// the whole point, so the trace is a silhouette that reads at arm's length,
/// with its line on top and a dot where it is now. It glides from one reading
/// to the next; see `TraceView`.
public struct Sparkline: View {
    public init(
        values: [Double], accent: Color, ceiling: Double? = 1,
        scaleCaption: String? = nil, peakCaption: ((Double) -> String)? = nil,
        timestamps: [Date] = [],
        format: @escaping (Double) -> String = { Format.percent($0, decimals: 1) },
        inspectorMetric: ProcessMetric? = nil
    ) {
        self.values = values
        self.accent = accent
        self.ceiling = ceiling
        self.scaleCaption = scaleCaption
        self.peakCaption = peakCaption
        self.timestamps = timestamps
        self.format = format
        self.inspectorMetric = inspectorMetric
    }

    public var values: [Double]
    public var accent: Color
    /// Fixed upper bound; `nil` autoscales to the visible peak.
    public var ceiling: Double? = 1
    /// Printed in the top-left corner. An autoscaled graph is unreadable
    /// without it — the same shape means 2 KB/s or 2 GB/s.
    public var scaleCaption: String?
    /// The same corner, captioned from the peak of what is actually plotted —
    /// the graph may be showing less than the series it was handed, and a
    /// caption worked out by the caller would be the peak of the whole of it.
    public var peakCaption: ((Double) -> String)?
    /// When each of `values` was sampled, same order and length. Supplied, the
    /// hover readout can say which second the pointer is over as well as what
    /// the reading was.
    public var timestamps: [Date] = []
    /// Renders a sample for the hover readout. Defaults to a percentage
    /// because most series here are one.
    public var format: (Double) -> String = { Format.percent($0, decimals: 1) }
    /// Which resource the process breakdown should open on. Supplying it is
    /// what makes the graph clickable.
    ///
    /// A few series have no per-process counterpart — there is no per-process
    /// temperature, and `ProcessRow` carries no network figures — so those
    /// graphs open on CPU. That is not a fudge: "what was running when the
    /// network went wild" is the question being asked, and the breakdown
    /// window lets the user switch resource from there anyway.
    public var inspectorMetric: ProcessMetric?

    @Environment(\.inspectGraph) private var inspectGraph
    @Environment(\.graphSpan) private var span
    @Environment(\.dashboardStyle) private var style

    /// Pointer position in the graph's own coordinates, `nil` when away.
    @State private var pointer: CGPoint?
    /// The graph's size, for working out which sample is under the pointer.
    @State private var size = CGSize.zero

    private var isClickable: Bool {
        inspectorMetric != nil && inspectGraph.isAvailable && !timestamps.isEmpty
    }

    /// The part of the series on show: the newest `span` samples.
    private struct Plot {
        var values: [Double]
        var timestamps: [Date]
        var slots: Int

        var peak: Double { values.max() ?? 0 }
    }

    /// Resolved once per pass and handed down, like the ranked rows of the
    /// process card — the buffers are rebuilt as arrays on every read.
    private var plot: Plot {
        let slots = max(2, span)
        guard values.count > slots else {
            return Plot(values: values, timestamps: timestamps, slots: slots)
        }
        let start = values.count - slots
        // Timestamps ride the same indices wherever they were supplied.
        let times = timestamps.count == values.count
            ? Array(timestamps[start...]) : timestamps
        return Plot(values: Array(values[start...]), timestamps: times, slots: slots)
    }

    private func upperBound(of plot: Plot) -> Double {
        if let ceiling { return max(ceiling, 0.0001) }
        return max(plot.values.max() ?? 1, 0.0001)
    }

    private func geometry(of plot: Plot, in size: CGSize) -> TraceGeometry {
        TraceGeometry(size: size, slots: plot.slots, look: .graph)
    }

    public var body: some View {
        let plot = self.plot
        let caption = peakCaption.map { $0(plot.peak) } ?? scaleCaption
        // Drawing with no child views: routed through a layout container,
        // every sample would relayout the panel's whole view tree.
        return TraceView(
            values: values, slots: plot.slots, range: 0...upperBound(of: plot), accent: accent,
            // Held still under the pointer, so the marker is on the trace.
            still: pointer != nil,
            // A window's graphs are tall enough to be read against a scale,
            // so they get one: quarter rules, drawn under the trace.
            rules: style.isWindow)
        .overlay {
            if let pointer {
                Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                    let geometry = self.geometry(of: plot, in: size)
                    guard let index = geometry.nearest(to: pointer.x, of: plot.values.count) else { return }
                    let fraction = plot.values[index] / upperBound(of: plot)
                    let point = CGPoint(
                        x: geometry.x(index, of: plot.values.count),
                        y: size.height - geometry.height(fraction))
                    drawMarker(at: index, plot: plot, point: point, in: size, context: &context)
                }
                .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .overlay(alignment: .topLeading) {
            // The caption steps aside while the pointer is down: both it and
            // the readout want the top of the graph, and on a 190-point-wide
            // trace they would sit on top of each other.
            if let caption, pointer == nil {
                Text(caption)
                    .font(.system(size: style.scaled(8.5)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    // The caption used to sit over near-empty space. Against a
                    // solid fill it needs something to sit on, or an autoscaled
                    // graph — whose peak always touches the top — hides it.
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0.5)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(.background.opacity(0.75)))
            }
        }
        // Without this the pointer is only tracked over the trace's own pixels,
        // so the readout blinks out every time the series dips below the
        // cursor — which is most of the graph on a quiet machine.
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): pointer = location
            case .ended: pointer = nil
            }
        }
        .onHover { inside in
            guard isClickable else { return }
            // `set` rather than `push`/`pop`: the popover can be torn down
            // while the pointer is still inside the graph, and an unbalanced
            // push leaves the whole system stuck on a pointing hand.
            (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
        }
        // A graph can go with the pointer still over it — a card's detail
        // folding away, a window closing — and then no hover-out ever comes
        // to put the arrow back.
        .onDisappear { if pointer != nil, isClickable { NSCursor.arrow.set() } }
        .onTapGesture { location in if isClickable { selectSample(atX: location.x) } }
        .help(isClickable ? "Click to see which processes were responsible" : "")
        // The trace itself is decoration — its numbers are read out by the
        // card around it — but once it opens a window it is a control, and a
        // control has to be reachable without a pointer.
        .accessibilityElement()
        .accessibilityHidden(!isClickable)
        .accessibilityLabel("Process breakdown")
        .accessibilityHint("Opens the processes responsible for this graph")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if let last = timestamps.last { inspect(at: last) } }
    }

    /// Resolves the click to the sample under it — the one the crosshair sits
    /// on, by the same arithmetic, so the window opens on the instant the user
    /// was actually pointing at rather than one rounded differently from the
    /// readout they just read. Taken from the click rather than the hover: a
    /// click with no pointer movement inside the graph before it — a panel
    /// opened or scrolled under a still pointer — has no hover position, and
    /// was dropped.
    private func selectSample(atX x: CGFloat) {
        guard size.width > 0 else { return }
        let plot = self.plot
        guard let index = geometry(of: plot, in: size).nearest(to: x, of: plot.values.count),
              index < plot.timestamps.count
        else { return }
        inspect(at: plot.timestamps[index])
    }

    private func inspect(at date: Date) {
        guard let inspectorMetric else { return }
        // Opening the breakdown window closes the transient popover under the
        // pointer, so the balancing `onHover(false)` that would put the arrow
        // back never arrives — reset before handing off.
        NSCursor.arrow.set()
        inspectGraph(inspectorMetric, at: date)
    }

    // MARK: Hover readout

    /// Crosshair, dot and label for the sample nearest the pointer.
    private func drawMarker(
        at index: Int, plot: Plot, point: CGPoint, in size: CGSize,
        context: inout GraphicsContext
    ) {
        var guide = Path()
        guide.move(to: CGPoint(x: point.x, y: 0))
        guide.addLine(to: CGPoint(x: point.x, y: size.height))
        context.stroke(
            guide, with: .color(Color.primary.opacity(0.35)),
            style: StrokeStyle(lineWidth: 1))

        // A hole punched out of the trace with the accent in the middle of it.
        // An accent-coloured dot alone would be lost: it sits on a line and a
        // fill of the same colour.
        let dot = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
        context.fill(Path(ellipseIn: dot), with: .color(Palette.graphMarker))
        context.fill(Path(ellipseIn: dot.insetBy(dx: 2.5, dy: 2.5)), with: .color(accent))

        // Measured against a box it cannot fill, so the width that comes back
        // is the caption's natural one line rather than however many lines it
        // would wrap to inside the graph.
        let unbounded = CGSize(width: 1000, height: 100)
        var label = context.resolve(styled(caption(for: index, in: plot, form: .full)))
        var text = label.measure(in: unbounded)
        // The throughput graphs are 190 points wide, which a wall-clock time
        // and a long rate do not always both fit into. Rather than wrap or
        // spill over the card, the caption gives up precision a step at a time.
        for form in [CaptionForm.shortTime, .valueOnly] where text.width + 7 > size.width {
            label = context.resolve(styled(caption(for: index, in: plot, form: form)))
            text = label.measure(in: unbounded)
        }

        let box = CGRect(
            x: min(max(point.x - (text.width + 7) / 2, 0), max(0, size.width - text.width - 7)),
            y: 0, width: text.width + 7, height: text.height + 3)
        context.fill(
            Path(roundedRect: box, cornerRadius: 3, style: .continuous),
            with: .color(Palette.graphMarker.opacity(0.92)))
        context.draw(label, in: box.insetBy(dx: 3.5, dy: 1.5))
    }

    private func styled(_ caption: String) -> Text {
        Text(caption)
            .font(.system(size: style.scaled(8.5), weight: .medium))
            .monospacedDigit()
    }

    private enum CaptionForm {
        case full
        /// Minutes and seconds only. The window is minutes long at most, so the
        /// hour is never in question and dropping it buys back a third of the width.
        case shortTime
        case valueOnly
    }

    private func caption(for index: Int, in plot: Plot, form: CaptionForm) -> String {
        let reading = format(plot.values[index])
        guard index < plot.timestamps.count, form != .valueOnly else { return reading }
        let date = plot.timestamps[index]
        let time = form == .full ? Format.clock(date) : Format.clockShort(date)
        return "\(time) · \(reading)"
    }
}

// MARK: - Header buttons

/// The symbol buttons along a panel's header: borderless and quiet at rest,
/// a tinted plate under the pointer. A bare glyph gives no sign of being a
/// button until it is clicked, and in a row of three there is no telling
/// where one target ends and the next begins.
public struct IconButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundStyle(isHovering ? Color.primary : Color.secondary)
            .frame(width: 26, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(
                        configuration.isPressed ? 0.15 : isHovering ? 0.08 : 0)))
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(Motion.responsive, value: configuration.isPressed)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovering = $0 }
    }
}

// MARK: - Disclosure

/// The chevron row a card puts under its summary to offer the rest.
///
/// Cards lead with the two or three numbers that answer "is anything wrong",
/// and fold the supporting detail behind this. Everything a card knows is still
/// one click away; none of it is in the way of the reading that is taken twenty
/// times a day.
public struct ExpandButton: View {
    /// `spokenTitle` names what the row reveals for VoiceOver when the visible
    /// title is a verb that flips with the state ("More detail" / "Less") —
    /// prefixed with Show or Hide, the visible one read "Hide Less".
    public init(title: String, spokenTitle: String? = nil, expanded: Binding<Bool>) {
        self.title = title
        self.spokenTitle = spokenTitle
        self._expanded = expanded
    }

    public var title: String
    public var spokenTitle: String?
    @Binding public var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    public var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : Motion.responsive) { expanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .dashFont(8, weight: .bold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(title)
                    .dashFont(10, weight: .medium)
                Spacer()
            }
            .foregroundStyle(isHovering ? .primary : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .accessibilityLabel("\(expanded ? "Hide" : "Show") \(spokenTitle ?? title)")
    }
}

// MARK: - Segmented bar

public struct BarSegment: Identifiable, Sendable {
    public init(label: String, bytes: UInt64, color: Color) {
        self.label = label
        self.bytes = bytes
        self.color = color
    }

    public var id: String { label }
    public var label: String
    public var bytes: UInt64
    public var color: Color
}

/// Proportional stacked bar with a legend, used for the memory breakdown.
public struct SegmentedBar: View {
    public init(segments: [BarSegment], total: UInt64, showLegend: Bool = true) {
        self.segments = segments
        self.total = total
        self.showLegend = showLegend
    }

    public var segments: [BarSegment]
    public var total: UInt64
    public var showLegend: Bool = true

    private var visible: [BarSegment] { segments.filter { $0.bytes > 0 } }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SegmentsBar(segments: visible.map { (fraction(of: $0), $0.color) })
            .frame(height: 8)

            if showLegend {
                // Two columns rather than three: at a third of the card's width
                // a label like "Compressed" wraps mid-word.
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 2),
                    alignment: .leading, spacing: 4
                ) {
                    ForEach(visible) { segment in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(segment.color)
                                .frame(width: 6, height: 6)
                            Text(segment.label)
                                .dashFont(9.5)
                                .foregroundStyle(.secondary)
                            Text(Format.bytes(segment.bytes))
                                .dashFont(9.5, weight: .medium)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func fraction(of segment: BarSegment) -> Double {
        total > 0 ? min(1, Double(segment.bytes) / Double(total)) : 0
    }
}

// MARK: - Core grid

/// One bar per logical core, grouped by cluster. Efficiency and performance
/// cores get different accents because their loads mean different things.
public struct CoreGrid: View {
    public init(loads: [Double], kinds: [CoreKind]) {
        self.loads = loads
        self.kinds = kinds
    }

    public var loads: [Double]
    public var kinds: [CoreKind]

    @Environment(\.dashboardStyle) private var style

    public var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(loads.enumerated()), id: \.offset) { index, load in
                let kind = index < kinds.count ? kinds[index] : .unknown
                let accent = kind == .efficiency ? Palette.memory : Palette.cpu
                let clamped = min(1, max(0, load))

                VStack(spacing: 2) {
                    LevelBar(
                        // A core at rest still shows where it is.
                        fraction: max(0.02, clamped), accent: accent.opacity(0.35 + 0.65 * clamped),
                        axis: .vertical, corner: 2)
                        .frame(height: style.graph(26))

                    Text(kind == .unknown ? "\(index)" : kind.rawValue)
                        .dashFont(7, weight: .semibold)
                        .foregroundStyle(.tertiary)
                }
                .help("Core \(index) \(kind.description) — \(Format.percent(load))")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Core \(index), \(kind.description)")
                .accessibilityValue(Format.percent(load))
            }
        }
    }
}

// MARK: - Rows

/// Label on the left, value on the right — the workhorse row of the dashboard.
public struct StatRow: View {
    public init(label: String, value: String, tint: Color? = nil, symbol: String? = nil) {
        self.label = label
        self.value = value
        self.tint = tint
        self.symbol = symbol
    }

    public var label: String
    public var value: String
    public var tint: Color?
    public var symbol: String?

    public var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .dashFont(9)
                    .foregroundStyle(.tertiary)
                    .dashFrame(width: 12)
            }
            Text(label).metricLabel()
            Spacer(minLength: 6)
            Text(value)
                .metricValue(size: 11)
                .foregroundStyle(tint ?? .primary)
        }
    }
}

/// Compact label-over-value pair, for dense multi-column blocks.
public struct StatTile: View {
    public init(label: String, value: String, tint: Color? = nil) {
        self.label = label
        self.value = value
        self.tint = tint
    }

    public var label: String
    public var value: String
    public var tint: Color?

    public var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .dashFont(9)
                .foregroundStyle(.secondary)
            Text(value)
                .metricValue(size: 11.5, weight: .semibold)
                .foregroundStyle(tint ?? .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Thin horizontal meter used for per-process rows and fan speeds.
public struct MiniBar: View {
    public init(fraction: Double, accent: Color, height: CGFloat = 4) {
        self.fraction = fraction
        self.accent = accent
        self.height = height
    }

    public var fraction: Double
    public var accent: Color
    public var height: CGFloat = 4

    public var body: some View {
        // Drawn rather than laid out. There is one of these on every process
        // row, every fan and three more besides, and a GeometryReader each
        // pulled the whole panel into a layout pass on every sample.
        LevelBar(fraction: fraction, accent: accent)
        .frame(height: height)
    }
}
