import SwiftUI
import AppKit

/// A mutable box for a value the render produces and a gesture consumes.
/// Held in `@State` for its lifetime, not for its change notifications —
/// writing to it deliberately does not invalidate anything.
private final class SizeBox {
    var value: CGSize = .zero
}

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
/// The area under the trace is filled solid rather than faded away to nothing.
/// A fill that reaches two percent opacity at the baseline is a line graph with
/// extra steps: the eye has to follow a one-point stroke to read the shape, and
/// at this size — a couple of hundred points wide, forty tall, on a card the
/// user glances at — the shape is the whole point. Filling it makes the trace a
/// silhouette that reads at arm's length.
public struct Sparkline: View {
    public init(
        values: [Double], accent: Color, ceiling: Double? = 1, lineWidth: CGFloat = 1.4,
        scaleCaption: String? = nil, peakCaption: ((Double) -> String)? = nil,
        timestamps: [Date] = [],
        format: @escaping (Double) -> String = { Format.percent($0, decimals: 1) },
        inspectorMetric: ProcessMetric? = nil
    ) {
        self.values = values
        self.accent = accent
        self.ceiling = ceiling
        self.lineWidth = lineWidth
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
    public var lineWidth: CGFloat = 1.4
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
    /// The size the trace was last drawn at.
    ///
    /// A reference box written from inside the render, rather than `@State` or
    /// a `GeometryReader`. Only the click handler needs it, and it needs it
    /// after the fact — routing the size back through the view graph would
    /// invalidate the body on every sample to deliver a number that changes
    /// when the panel is resized, which is never.
    @State private var drawnSize = SizeBox()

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

    public var body: some View {
        let plot = self.plot
        let caption = peakCaption.map { $0(plot.peak) } ?? scaleCaption
        // `Canvas` rather than `GeometryReader` + shapes. The trace is pure
        // drawing with no child views, and routing it through a layout
        // container made every sample relayout the panel's whole view tree.
        return Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            drawnSize.value = size
            // A window's graphs are tall enough to be read against a scale,
            // so they get one: quarter rules, drawn under the trace where the
            // card shows through and scored into it where it does not.
            if style.isWindow { drawRules(in: size, context: &context, over: false) }
            let points = coordinates(of: plot, in: size, bound: upperBound(of: plot))
            guard points.count > 1 else { return }

            var line = Path()
            line.move(to: points[0])
            for point in points.dropFirst() { line.addLine(to: point) }

            var fill = line
            fill.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
            fill.addLine(to: CGPoint(x: points[0].x, y: size.height))
            fill.closeSubpath()

            // Barely a gradient — the peaks give back a little of the card
            // behind them so a tall trace does not read as a solid block, and
            // everything from mid-height down is the accent at full strength.
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [accent.opacity(0.82), accent]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            // Miter, not round: rounding the joins of a filled silhouette
            // sands the peaks off, and the peaks are the interesting part.
            context.stroke(line, with: .color(accent), style: StrokeStyle(
                lineWidth: lineWidth, lineCap: .butt, lineJoin: .miter))

            // A rule along the baseline, drawn the full width rather than only
            // under the samples. It gives the graph a floor to stand on while
            // the buffer is still filling from the left, and keeps a series
            // sitting at zero — an idle GPU, a quiet network — visible as a
            // flat line instead of an empty rectangle.
            context.fill(
                Path(CGRect(x: 0, y: size.height - 1.5, width: size.width, height: 1.5)),
                with: .color(accent))

            if style.isWindow { drawRules(in: size, context: &context, over: true) }

            if let pointer, let index = nearestIndex(to: pointer.x, in: points) {
                drawMarker(at: index, plot: plot, points: points, in: size, context: &context)
            }
        }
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

    /// Rules at a quarter, a half and three quarters of the scale. Under the
    /// trace they are a hairline of the label colour; over it they are the
    /// card's own ground showing through, so the fill reads as scored rather
    /// than struck out.
    private func drawRules(in size: CGSize, context: inout GraphicsContext, over: Bool) {
        var rules = Path()
        for fraction in [0.25, 0.5, 0.75] {
            let y = (size.height * CGFloat(fraction)).rounded() + 0.5
            rules.move(to: CGPoint(x: 0, y: y))
            rules.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(
            rules,
            with: .color(over ? Palette.graphMarker.opacity(0.16) : Color.primary.opacity(0.07)),
            style: StrokeStyle(lineWidth: 1, dash: over ? [] : [2, 3]))
    }

    /// Resolves the click to the sample under it — the one the crosshair sits
    /// on, by the same arithmetic, so the window opens on the instant the user
    /// was actually pointing at rather than one rounded differently from the
    /// readout they just read. Taken from the click rather than the hover: a
    /// click with no pointer movement inside the graph before it — a panel
    /// opened or scrolled under a still pointer — has no hover position, and
    /// was dropped.
    private func selectSample(atX x: CGFloat) {
        let size = drawnSize.value
        guard size.width > 0 else { return }
        let plot = self.plot
        let points = coordinates(of: plot, in: size, bound: upperBound(of: plot))
        guard let index = nearestIndex(to: x, in: points),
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
        at index: Int, plot: Plot, points: [CGPoint], in size: CGSize,
        context: inout GraphicsContext
    ) {
        let point = points[index]

        var guide = Path()
        guide.move(to: CGPoint(x: point.x, y: 0))
        guide.addLine(to: CGPoint(x: point.x, y: size.height))
        context.stroke(
            guide, with: .color(Palette.graphMarker.opacity(0.55)),
            style: StrokeStyle(lineWidth: 1))

        // A hole punched out of the fill with the accent in the middle of it.
        // An accent-coloured dot alone would be invisible: it sits on top of a
        // solid block of the same colour.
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

    /// Index of the plotted sample closest to a horizontal position. Points are
    /// evenly spaced, so this is arithmetic rather than a search — the callback
    /// runs on every pointer move.
    private func nearestIndex(to x: CGFloat, in points: [CGPoint]) -> Int? {
        guard points.count > 1 else { return nil }
        let step = points[1].x - points[0].x
        guard step > 0 else { return nil }
        let offset = (x - points[0].x) / step
        return min(points.count - 1, max(0, Int(offset.rounded())))
    }

    private func coordinates(of plot: Plot, in size: CGSize, bound: Double) -> [CGPoint] {
        let values = plot.values
        guard values.count > 1 else { return [] }
        // Always plot against the full span so a partially filled buffer
        // grows in from the left rather than stretching.
        let slots = max(values.count, plot.slots)
        let step = size.width / CGFloat(slots - 1)
        let leadingOffset = CGFloat(slots - values.count) * step

        return values.enumerated().map { index, value in
            let clamped = min(max(value, 0), bound)
            return CGPoint(
                x: leadingOffset + CGFloat(index) * step,
                y: size.height - CGFloat(clamped / bound) * size.height)
        }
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

    public var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right")
                    .dashFont(8, weight: .bold)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(title)
                    .dashFont(10, weight: .medium)
                Spacer()
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                context.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size),
                                      cornerRadius: size.height / 2))
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .color(Palette.trackBackground))

                // The gaps come out of the bar's own width, so segments that
                // add up to the total fill it exactly. Taken on top of it, they
                // pushed the last segment past the end, where a Mac with its
                // memory full of cache lost the tail of "Cached" to the clip.
                let segments = visible
                let usable = max(0, size.width - CGFloat(max(0, segments.count - 1)))
                var x: CGFloat = 0
                for segment in segments {
                    let width = self.width(for: segment, in: usable)
                    context.fill(
                        Path(CGRect(x: x, y: 0, width: width, height: size.height)),
                        with: .color(segment.color))
                    // A one-point gap keeps adjacent segments distinguishable
                    // where their colours are close.
                    x += width + 1
                    if x >= size.width { break }
                }
            }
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

    private func width(for segment: BarSegment, in available: CGFloat) -> CGFloat {
        guard total > 0 else { return 0 }
        let fraction = Double(segment.bytes) / Double(total)
        return max(2, available * CGFloat(min(1, fraction)))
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

    public var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(loads.enumerated()), id: \.offset) { index, load in
                let kind = index < kinds.count ? kinds[index] : .unknown
                let accent = kind == .efficiency ? Palette.memory : Palette.cpu
                let clamped = min(1, max(0, load))

                VStack(spacing: 2) {
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Palette.trackBackground)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(accent.opacity(0.35 + 0.65 * clamped))
                            .frame(height: max(2, 26 * CGFloat(clamped)))
                    }
                    .frame(height: 26)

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
        Canvas(opaque: false, rendersAsynchronously: false) { context, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size),
                             cornerRadius: size.height / 2)
            context.fill(track, with: .color(Palette.trackBackground))

            // The two-point floor keeps a small value visible; zero is not a
            // small value. "Swap: not in use" and an idle process row used to
            // draw the same sliver as something genuinely in use.
            let clamped = CGFloat(min(1, max(0, fraction)))
            guard clamped > 0 else { return }
            let width = max(2, size.width * clamped)
            let bar = Path(
                roundedRect: CGRect(x: 0, y: 0, width: width, height: size.height),
                cornerRadius: size.height / 2)
            context.fill(bar, with: .color(accent))
        }
        .frame(height: height)
    }
}
