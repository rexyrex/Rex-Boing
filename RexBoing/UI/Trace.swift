import SwiftUI
import AppKit
import QuartzCore

// A history graph that glides.
//
// Readings come once a second or two, and a graph that redraws itself on each
// of them moves in ticks: the whole trace jumps a step to the left, and an
// autoscaled one jumps in height as well. Here a new reading is drawn just past
// the right edge and the trace slides it into view over the time until the
// next one is due, with the scale easing alongside.
//
// The sliding is Core Animation's. The trace is drawn once per reading into a
// layer of its own, as it always was, and what moves between readings is that
// finished picture, on the window server's clock: the app does no work for the
// frames in between, and none at all while the window is covered.

/// How a trace is drawn.
public struct TraceLook: Equatable, Sendable {
    /// The fill's opacity at the top of the graph and along its foot.
    var fillTop: Double
    var fillFoot: Double
    var lineWidth: CGFloat
    /// A line along the foot, the full width: a floor to stand on while the
    /// history is still filling, and what keeps a series sitting at zero
    /// visible.
    var baseline: Bool
    /// Room kept at the top so a trace at its ceiling is still a whole line.
    var headroom: CGFloat
    /// The radius of the dot at the newest reading; 0 for none.
    var head: CGFloat
    /// How far short of the right edge the newest reading sits, so that its
    /// dot is whole.
    var trailing: CGFloat

    /// A card's graph: filled enough to read as a silhouette at arm's length.
    public static let graph = TraceLook(
        fillTop: 0.66, fillFoot: 0.24, lineWidth: 1.6, baseline: true, headroom: 2, head: 2.5, trailing: 4)
    /// The trace along the foot of a tile: which way the number is heading.
    public static let tile = TraceLook(
        fillTop: 0.36, fillFoot: 0.06, lineWidth: 1.5, baseline: false, headroom: 3, head: 2.25,
        // Clear of the tile's rounded corner, too.
        trailing: 9)
}

/// Where a trace's readings fall: shared by the drawing and by whatever has to
/// point at one of them.
struct TraceGeometry {
    var size: CGSize
    var slots: Int
    var look: TraceLook

    var step: CGFloat { max(0, size.width - look.trailing) / CGFloat(max(1, slots - 1)) }
    var rightmost: CGFloat { size.width - look.trailing }

    /// The horizontal position of reading `index` of `count`, newest last.
    func x(_ index: Int, of count: Int) -> CGFloat {
        rightmost - CGFloat(count - 1 - index) * step
    }

    /// The height above the foot of a reading at `fraction` of the scale.
    func height(_ fraction: Double) -> CGFloat {
        CGFloat(min(1, max(0, fraction))) * max(0, size.height - look.headroom)
    }

    func nearest(to x: CGFloat, of count: Int) -> Int? {
        guard count > 1, step > 0 else { return nil }
        let index = CGFloat(count - 1) - (rightmost - x) / step
        return min(count - 1, max(0, Int(index.rounded())))
    }
}

/// The gliding trace itself. Takes no part in hit-testing: whoever shows it
/// decides what pointing at it does.
public struct TraceView: NSViewRepresentable {
    /// Newest last. More than `slots` of them are welcome: the extra ones are
    /// what slides out on the left.
    var values: [Double]
    var slots: Int
    var range: ClosedRange<Double>
    var accent: Color
    var look: TraceLook
    /// Holds the trace still, each reading in its final place, for a pointer
    /// that is reading it.
    var still: Bool
    /// Rules at the quarters of the scale, for a graph tall enough to be read
    /// against one.
    var rules: Bool

    public init(
        values: [Double], slots: Int, range: ClosedRange<Double>, accent: Color,
        look: TraceLook = .graph, still: Bool = false, rules: Bool = false
    ) {
        self.values = values
        self.slots = max(2, slots)
        self.range = range
        self.accent = accent
        self.look = look
        self.still = still
        self.rules = rules
    }

    public func makeNSView(context: Context) -> TraceNSView { TraceNSView() }

    public func updateNSView(_ view: TraceNSView, context: Context) {
        view.show(
            values: values, slots: slots, range: range, accent: NSColor(accent), look: look,
            still: still || context.environment.accessibilityReduceMotion, rules: rules)
    }

    public static func dismantleNSView(_ view: TraceNSView, coordinator: ()) { view.settle() }
}

public final class TraceNSView: NSView {
    private struct Model: Equatable {
        var values: [Double] = []
        var slots = 2
        var low = 0.0
        var high = 1.0
        var accent = NSColor.clear
        var look = TraceLook.graph

        func fraction(_ value: Double) -> Double { (value - low) / max(high - low, .leastNonzeroMagnitude) }
    }

    /// The layer the trace is drawn into, a little wider than the view: two
    /// readings that have left on the left are still there to slide out.
    private final class Picture: CALayer {
        var model = Model()
        var geometry = TraceGeometry(size: .zero, slots: 2, look: .graph)

        override init() {
            super.init()
            // Everything about it is animated on purpose or not at all.
            actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
            needsDisplayOnBoundsChange = true
        }

        /// Core Animation copies a layer to present it.
        override init(layer: Any) {
            super.init(layer: layer)
            guard let other = layer as? Picture else { return }
            model = other.model
            geometry = other.geometry
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func draw(in context: CGContext) {
            let count = model.values.count
            guard count > 1, bounds.width > 0 else { return }
            let step = geometry.step
            let line = CGMutablePath()
            for (index, value) in model.values.enumerated() {
                let point = CGPoint(
                    x: bounds.width - CGFloat(count - 1 - index) * step,
                    y: geometry.height(model.fraction(value)))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            let fill = CGMutablePath()
            fill.addPath(line)
            fill.addLine(to: CGPoint(x: bounds.width, y: 0))
            fill.addLine(to: CGPoint(x: bounds.width - CGFloat(count - 1) * step, y: 0))
            fill.closeSubpath()

            let look = model.look
            let accent = model.accent
            let colors = [
                accent.withAlphaComponent(accent.alphaComponent * look.fillFoot).cgColor,
                accent.withAlphaComponent(accent.alphaComponent * look.fillTop).cgColor,
            ]
            context.saveGState()
            context.addPath(fill)
            context.clip()
            if let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: [0, 1]) {
                context.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: 0, y: geometry.size.height), options: [])
            }
            context.restoreGState()

            context.addPath(line)
            context.setStrokeColor(accent.cgColor)
            context.setLineWidth(look.lineWidth)
            context.setLineJoin(.round)
            context.setLineCap(.butt)
            context.strokePath()
        }
    }

    private let clip = CALayer()
    private let picture = Picture()
    private let ruleLayer = CAShapeLayer()
    private let floor = CALayer()
    private let head = CALayer()
    private let halo = CALayer()
    private let dot = CALayer()

    private var model = Model()
    private var still = false
    private var rules = false
    private var drawnSize = CGSize.zero
    private var revealed = false
    /// The glide under way: how far right of its place the trace began, when,
    /// and for how long.
    private var glide: (from: CGFloat, began: CFTimeInterval, duration: CFTimeInterval)?
    /// When the last reading came, and the time between the last few.
    private var lastArrival: CFTimeInterval?
    private var gaps: [CFTimeInterval] = []
    /// The usual time between two readings: the middle one of the last few,
    /// so that one gap — a flat trace that needed no drawing for a while, a
    /// late reading — doesn't slow the glide down.
    private var pace: CFTimeInterval { gaps.isEmpty ? 1 : gaps.sorted()[gaps.count / 2] }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        let still: [String: CAAction] = [
            "position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(),
            "path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "transform": NSNull(),
        ]
        for layer in [clip, ruleLayer, floor, head, halo, dot] { layer.actions = still }
        clip.masksToBounds = true
        clip.anchorPoint = .zero
        picture.anchorPoint = CGPoint(x: 1, y: 0)
        ruleLayer.fillColor = nil
        ruleLayer.lineWidth = 1
        ruleLayer.lineDashPattern = [2, 3]
        clip.addSublayer(picture)
        head.addSublayer(halo)
        head.addSublayer(dot)
        for sublayer in [ruleLayer, floor, clip, head] { layer?.addSublayer(sublayer) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    public override var isOpaque: Bool { false }

    // MARK: Taking readings

    func show(
        values: [Double], slots: Int, range: ClosedRange<Double>, accent: NSColor, look: TraceLook,
        still: Bool, rules: Bool
    ) {
        var next = Model()
        // Two more than fit: the ones on their way out.
        next.values = Array(values.suffix(slots + 2))
        next.slots = slots
        next.low = range.lowerBound
        next.high = max(range.upperBound, range.lowerBound + 0.0001)
        next.accent = accent
        next.look = look

        let wasStill = self.still
        self.still = still
        let rulesChanged = rules != self.rules
        self.rules = rules
        if still, !wasStill { settle() }
        guard next != model else {
            if rulesChanged { needsLayout = true }
            return
        }
        let previous = model
        model = next

        // One reading further along the same history slides; anything else — a
        // first history, another machine's, a gap — is simply drawn.
        let now = CACurrentMediaTime()
        let follows = Self.follows(next.values, previous.values)
        if follows {
            if let lastArrival, now - lastArrival < 12 {
                gaps = gaps.suffix(4) + [max(0.4, now - lastArrival)]
            }
            lastArrival = now
        }
        guard bounds.width > 0, drawnSize == bounds.size, window != nil else {
            needsLayout = true
            return
        }
        redraw()
        if revealed, !still, previous.values.count > 1, previous.slots == next.slots {
            animate(from: previous, slides: follows, now: now)
        } else {
            settle()
            reveal()
        }
    }

    /// Whether `new` is `old` with one reading added at the end (and the
    /// oldest gone, once there are enough of them).
    private static func follows(_ new: [Double], _ old: [Double]) -> Bool {
        guard new.count > 1, old.count > 1, new.count - old.count <= 1, new.count >= old.count else { return false }
        let checked = min(12, old.count - 1)
        return new.dropLast().suffix(checked).elementsEqual(old.suffix(checked))
    }

    public override func layout() {
        super.layout()
        guard bounds.size != drawnSize || rulesDrawn != rules else { return }
        settle()
        redraw()
        reveal()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settle() } else { needsLayout = true }
    }

    // MARK: Drawing

    private var rulesDrawn = false

    private var geometry: TraceGeometry { TraceGeometry(size: bounds.size, slots: model.slots, look: model.look) }

    /// Puts every layer where it belongs once nothing moves.
    private func redraw() {
        drawnSize = bounds.size
        guard bounds.width > 0, bounds.height > 0 else { return }
        let geometry = self.geometry
        let scale = window?.backingScaleFactor ?? 2
        let count = model.values.count

        clip.bounds = CGRect(x: 0, y: 0, width: geometry.rightmost, height: bounds.height)
        clip.position = .zero
        picture.model = model
        picture.geometry = geometry
        picture.contentsScale = scale
        picture.bounds = CGRect(
            x: 0, y: 0, width: geometry.rightmost + 2 * geometry.step, height: bounds.height)
        picture.position = CGPoint(x: geometry.rightmost, y: 0)
        picture.setNeedsDisplay()

        var ground = NSColor.clear.cgColor
        var rule = ground
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ground = model.accent.withAlphaComponent(model.accent.alphaComponent * 0.55).cgColor
            rule = NSColor.labelColor.withAlphaComponent(0.09).cgColor
        }
        floor.isHidden = !model.look.baseline
        floor.backgroundColor = ground
        floor.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)

        rulesDrawn = rules
        ruleLayer.isHidden = !rules
        if rules {
            let path = CGMutablePath()
            for quarter in [0.25, 0.5, 0.75] {
                let y = geometry.height(quarter).rounded() + 0.5
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            ruleLayer.path = path
            ruleLayer.strokeColor = rule
        }

        let radius = model.look.head
        head.isHidden = radius == 0 || count < 2
        if let last = model.values.last, radius > 0 {
            head.position = CGPoint(x: geometry.rightmost, y: headHeight(last, geometry))
            halo.bounds = CGRect(x: 0, y: 0, width: radius * 4.4, height: radius * 4.4)
            halo.cornerRadius = radius * 2.2
            halo.backgroundColor = model.accent.withAlphaComponent(model.accent.alphaComponent * 0.28).cgColor
            dot.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            dot.cornerRadius = radius
            dot.backgroundColor = model.accent.cgColor
        }
    }

    /// The dot stays whole at the foot of the graph.
    private func headHeight(_ value: Double, _ geometry: TraceGeometry) -> CGFloat {
        max(model.look.head, geometry.height(model.fraction(value)))
    }

    // MARK: Moving

    /// Thirty frames a second: a trace crosses a couple of points in that
    /// time, and twice as many would only cost twice as much.
    private static let frames = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)

    private func animate(from previous: Model, slides: Bool, now: CFTimeInterval) {
        let geometry = self.geometry
        let step = geometry.step
        guard step > 0 else { return }

        // Picked up where the last glide is, so a reading that comes early
        // doesn't make the trace jump, and one that comes late finds it at
        // rest.
        var offset: CGFloat = 0
        if let glide {
            offset = glide.from * CGFloat(max(0, 1 - (now - glide.began) / glide.duration))
        }
        offset = min(2 * step, offset + (slides ? step : 0))
        // A little longer than a reading takes, or the trace would stop short
        // and start again with every one that is a moment late. However far
        // behind it is, it has that long to catch up, so it settles a tenth of
        // a step behind rather than falling further back with each reading.
        let duration = slides ? max(0.25, pace * 1.1) : 0.35
        glide = offset > 0 ? (offset, now, duration) : nil

        // The same readings on the old scale, then easing to the new one.
        let shown = picture.presentation()
        let shownScale = (shown?.value(forKeyPath: "transform.scale.y") as? CGFloat) ?? 1
        let shownRise = (shown?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? 0
        let span = previous.high - previous.low
        let usable = max(0, geometry.size.height - geometry.look.headroom)
        let scaleFrom = shownScale * CGFloat((model.high - model.low) / span)
        let riseFrom = shownScale * CGFloat((model.low - previous.low) / span) * usable + shownRise
        let rescales = abs(scaleFrom - 1) > 0.002 || abs(riseFrom) > 0.1
        guard offset > 0 || rescales else { return }

        // The trace and the dot riding on its end are moved by the same
        // numbers, sampled at the same moments, so the dot never leaves the
        // line.
        let count = model.values.count
        var times: [Double] = (0...16).map { Double($0) / 16 }
        if offset > step { times.append(Double(1 - step / offset)) }
        times.sort()
        var scales: [CGFloat] = []
        var rises: [CGFloat] = []
        var heights: [CGFloat] = []
        for time in times {
            let settled = min(1, time / 0.6)
            let remaining = CGFloat((1 - settled) * (1 - settled))
            let scale = 1 + (scaleFrom - 1) * remaining
            let rise = riseFrom * remaining
            scales.append(scale)
            rises.append(rise)
            let behind = Double(offset * CGFloat(1 - time) / step)
            let whole = min(count - 1, Int(behind))
            let newer = model.values[count - 1 - whole]
            let older = model.values[max(0, count - 2 - whole)]
            let value = newer + (older - newer) * (behind - Double(whole))
            let height = geometry.height(model.fraction(value)) * scale + rise
            heights.append(min(usable, max(model.look.head, height)))
        }

        func keyframes(_ keyPath: String, _ values: [CGFloat]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.keyTimes = times.map { NSNumber(value: $0) }
            animation.duration = duration
            animation.preferredFrameRateRange = Self.frames
            return animation
        }
        if offset > 0 {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = offset
            slide.toValue = 0
            slide.duration = duration
            slide.preferredFrameRateRange = Self.frames
            picture.add(slide, forKey: "slide")
        } else {
            picture.removeAnimation(forKey: "slide")
        }
        if rescales {
            picture.add(keyframes("transform.scale.y", scales), forKey: "scale")
            picture.add(keyframes("transform.translation.y", rises), forKey: "rise")
        } else {
            picture.removeAnimation(forKey: "scale")
            picture.removeAnimation(forKey: "rise")
        }
        head.add(keyframes("position.y", heights), forKey: "ride")
    }

    /// Ends whatever moves, leaving every reading in its place.
    func settle() {
        glide = nil
        for layer in [picture, head] as [CALayer] { layer.removeAllAnimations() }
    }

    /// The first time there is something to show, it rises from the foot.
    private func reveal() {
        guard !revealed, model.values.count > 1, bounds.width > 0, window != nil else { return }
        revealed = true
        guard !still else { return }
        let rise = CASpringAnimation(perceptualDuration: 0.55, bounce: 0.12)
        rise.keyPath = "transform.scale.y"
        rise.fromValue = 0.02
        rise.toValue = 1
        rise.duration = rise.settlingDuration
        clip.add(rise, forKey: "reveal")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.35
        clip.add(fade, forKey: "fade")
        let late = CAKeyframeAnimation(keyPath: "opacity")
        late.values = [0, 0, 1]
        late.keyTimes = [0, 0.6, 1]
        late.duration = 0.6
        head.add(late, forKey: "fade")
    }
}
