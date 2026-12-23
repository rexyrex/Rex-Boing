import SwiftUI
import AppKit
import QuartzCore

// What moves in the panels, and how.
//
// Two rules. Anything that changes with every reading — a trace, a bar, a
// core's column — is animated by Core Animation in the window server, never by
// SwiftUI: a dashboard has dozens of them, and redrawing each for every frame
// between two readings would make the app that watches the CPU one of its
// heavier users. And all of it stands still under Reduce Motion.

public enum Motion {
    /// Something answering the user: a panel opening, a row unfolding.
    public static let responsive = Animation.snappy(duration: 0.28, extraBounce: 0.02)
    /// Something taking its place as a reading changes.
    public static let settling = Animation.smooth(duration: 0.35)
    /// One view giving way to another.
    public static let passage = Animation.smooth(duration: 0.32, extraBounce: 0.04)
}

// MARK: - Coming and going

/// A card rising into place as its panel opens, each a moment after the one
/// before it.
private struct Entrance: ViewModifier {
    var order: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    func body(content: Content) -> some View {
        let shown = arrived || reduceMotion
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .scaleEffect(shown ? 1 : 0.985, anchor: .top)
            .onAppear {
                guard !arrived else { return }
                withAnimation(.smooth(duration: 0.38, extraBounce: 0.05).delay(Double(min(order, 8)) * 0.035)) {
                    arrived = true
                }
            }
    }
}

extension View {
    /// Brings this view in as the `order`th of its panel's.
    public func entrance(_ order: Int) -> some View { modifier(Entrance(order: order)) }
}

extension AnyTransition {
    /// A card's detail unfolding under its summary: the room opens first and
    /// the detail fades into it, and it is gone before the room closes.
    @MainActor public static var disclosure: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -6)).animation(.easeOut(duration: 0.22).delay(0.05)),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

// MARK: - Levels

/// A bar at some fraction of its length, easing to each new one.
public struct LevelBar: NSViewRepresentable {
    public enum Axis: Sendable { case horizontal, vertical }

    var fraction: Double
    var accent: Color
    var axis: Axis
    /// `nil` rounds the ends fully.
    var corner: CGFloat?

    public init(fraction: Double, accent: Color, axis: Axis = .horizontal, corner: CGFloat? = nil) {
        self.fraction = fraction
        self.accent = accent
        self.axis = axis
        self.corner = corner
    }

    public func makeNSView(context: Context) -> LevelsNSView { LevelsNSView() }

    public func updateNSView(_ view: LevelsNSView, context: Context) {
        view.show(
            [.init(fraction: fraction, color: NSColor(accent))], axis: axis, corner: corner, gap: 0,
            still: context.environment.accessibilityReduceMotion)
    }
}

/// Several levels end to end, together a share of the whole length.
struct SegmentsBar: NSViewRepresentable {
    var segments: [(fraction: Double, color: Color)]

    func makeNSView(context: Context) -> LevelsNSView { LevelsNSView() }

    func updateNSView(_ view: LevelsNSView, context: Context) {
        view.show(
            segments.map { .init(fraction: $0.fraction, color: NSColor($0.color)) },
            axis: .horizontal, corner: nil, gap: 1, still: context.environment.accessibilityReduceMotion)
    }
}

public final class LevelsNSView: NSView {
    struct Level: Equatable {
        var fraction: Double
        var color: NSColor
    }

    private let track = CALayer()
    private var fills: [CALayer] = []
    private var levels: [Level] = []
    private var axis = LevelBar.Axis.horizontal
    private var corner: CGFloat?
    private var gap: CGFloat = 0
    private var still = false
    private var shown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        track.masksToBounds = true
        layer?.addSublayer(track)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ levels: [Level], axis: LevelBar.Axis, corner: CGFloat?, gap: CGFloat, still: Bool) {
        guard levels != self.levels || axis != self.axis || still != self.still else { return }
        (self.levels, self.axis, self.corner, self.gap, self.still) = (levels, axis, corner, gap, still)
        place(animated: shown)
    }

    public override func layout() {
        super.layout()
        guard track.frame.size != bounds.size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        track.frame = bounds
        track.cornerRadius = corner ?? min(bounds.width, bounds.height) / 2
        paintTrack()
        CATransaction.commit()
        place(animated: false)
        guard !shown, bounds.width > 0, bounds.height > 0, window != nil else { return }
        shown = true
        guard !still else { return }
        // From nothing to its first level.
        for fill in fills {
            let grow = CABasicAnimation(keyPath: axis == .horizontal ? "transform.scale.x" : "transform.scale.y")
            grow.fromValue = 0
            grow.toValue = 1
            grow.duration = 0.6
            grow.timingFunction = Self.easing
            fill.add(grow, forKey: "grow")
        }
    }

    private static let easing = CAMediaTimingFunction(controlPoints: 0.22, 0.9, 0.3, 1)

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintTrack()
    }

    private func paintTrack() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = NSColor(Palette.trackBackground).cgColor
        }
    }

    private func place(animated: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        while fills.count < levels.count {
            let fill = CALayer()
            fill.anchorPoint = .zero
            track.addSublayer(fill)
            fills.append(fill)
        }
        CATransaction.begin()
        if animated, !still, window != nil {
            CATransaction.setAnimationDuration(0.5)
            CATransaction.setAnimationTimingFunction(Self.easing)
        } else {
            CATransaction.setDisableActions(true)
        }
        let length = axis == .horizontal ? bounds.width : bounds.height
        // The gaps come out of the bar's own length, so levels that add up to
        // the whole fill it exactly.
        let usable = max(0, length - gap * CGFloat(max(0, levels.count - 1)))
        var start: CGFloat = 0
        for (index, fill) in fills.enumerated() {
            guard index < levels.count else {
                fill.opacity = 0
                continue
            }
            let level = levels[index]
            let fraction = CGFloat(level.fraction.isFinite ? min(1, max(0, level.fraction)) : 0)
            // The two-point floor keeps a small value visible; zero is not a
            // small value. "Swap: not in use" must not draw the same sliver
            // as something genuinely in use.
            let extent = fraction > 0 ? max(2, usable * fraction) : 0
            fill.opacity = 1
            fill.backgroundColor = level.color.cgColor
            fill.cornerRadius = levels.count == 1 ? track.cornerRadius : 0
            switch axis {
            case .horizontal:
                fill.position = CGPoint(x: start, y: 0)
                fill.bounds = CGRect(x: 0, y: 0, width: extent, height: bounds.height)
            case .vertical:
                fill.position = CGPoint(x: 0, y: start)
                fill.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: extent)
            }
            start += extent + gap
        }
        CATransaction.commit()
    }
}

// MARK: - Pulse

/// A state's dot, alive: a ring leaves it with every reading that arrives, or
/// again and again while something is being waited for.
public struct PulseDot: NSViewRepresentable {
    public enum Rhythm: Equatable, Sendable {
        /// Just the dot.
        case still
        /// One ring each time the number changes.
        case beat(Double)
        /// Rings, one after another, for as long as it lasts.
        case waiting
    }

    var color: Color
    var size: CGFloat
    var rhythm: Rhythm

    public init(color: Color, size: CGFloat = 7, rhythm: Rhythm = .still) {
        self.color = color
        self.size = size
        self.rhythm = rhythm
    }

    public func makeNSView(context: Context) -> PulseNSView { PulseNSView() }

    public func updateNSView(_ view: PulseNSView, context: Context) {
        view.show(
            color: NSColor(color), size: size, rhythm: rhythm,
            still: context.environment.accessibilityReduceMotion)
    }

    public func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: PulseNSView, context: Context
    ) -> CGSize? { CGSize(width: size, height: size) }
}

public final class PulseNSView: NSView {
    private let ring = CALayer()
    private let dot = CALayer()
    private var color = NSColor.clear
    private var size: CGFloat = 0
    private var rhythm = PulseDot.Rhythm.still
    private var still = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        // The ring grows past the dot's own bounds.
        layer?.masksToBounds = false
        clipsToBounds = false
        ring.opacity = 0
        for sublayer in [ring, dot] { layer?.addSublayer(sublayer) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(color: NSColor, size: CGFloat, rhythm: PulseDot.Rhythm, still: Bool) {
        let before = self.rhythm
        let first = self.size == 0
        let changed = color != self.color || size != self.size
        (self.color, self.size, self.rhythm, self.still) = (color, size, rhythm, still)
        if changed {
            CATransaction.begin()
            // One state's colour turns into the next one's.
            if first || still { CATransaction.setDisableActions(true) } else { CATransaction.setAnimationDuration(0.3) }
            for sublayer in [ring, dot] {
                sublayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
                sublayer.cornerRadius = size / 2
                sublayer.backgroundColor = color.cgColor
            }
            CATransaction.commit()
            needsLayout = true
        }
        guard before != rhythm || (first && rhythm == .waiting) else { return }
        beat()
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [ring, dot] { sublayer.position = CGPoint(x: bounds.midX, y: bounds.midY) }
        CATransaction.commit()
    }

    /// A layer loses its animations when it leaves its window.
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, rhythm == .waiting { beat() }
    }

    private func beat() {
        ring.removeAnimation(forKey: "beat")
        guard !still, rhythm != .still else { return }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1
        grow.toValue = 2.6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.duration = rhythm == .waiting ? 1.3 : 0.9
        group.repeatCount = rhythm == .waiting ? .infinity : 1
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        ring.add(group, forKey: "beat")
    }
}

// MARK: - Scrolling

/// Scrollers that lie over the content and fade away, whatever kind of pointer
/// is attached. With a mouse, macOS gives a scroll view a permanent track, and
/// in a panel laid out to the point that pushes every card off centre.
private struct OverlayScrollers: NSViewRepresentable {
    /// The style was changed after the content had been laid out for another.
    var changed: () -> Void

    final class Finder: NSView {
        var changed: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            apply()
            // macOS puts every scroll view back to the preferred style when
            // that changes: a mouse plugged in, a trackpad connected.
            NotificationCenter.default.addObserver(
                self, selector: #selector(preferenceChanged),
                name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }

        /// After the scroll view has taken the new preference up.
        @objc private func preferenceChanged() {
            perform(#selector(apply), with: nil, afterDelay: 0)
        }

        @objc func apply() {
            guard let scroll = enclosingScrollView, scroll.scrollerStyle != .overlay else { return }
            scroll.scrollerStyle = .overlay
            // Not from inside the update this may be running in.
            DispatchQueue.main.async { [changed] in changed() }
        }
    }

    func makeNSView(context: Context) -> Finder {
        let view = Finder()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Finder, context: Context) { view.apply() }
}

private struct OverlayScrolling: ViewModifier {
    /// How often the style has been changed under the content.
    @State private var changes = 0

    func body(content: Content) -> some View {
        content
            // SwiftUI leaves the content room for a permanent track until it
            // next lays it out, which for a list that seldom changes can be
            // never. Another height, by less than can be seen, is a reason to.
            .padding(.bottom, changes.isMultiple(of: 2) ? 0 : 0.01)
            .background(OverlayScrollers { changes += 1 }.frame(width: 0, height: 0))
    }
}

extension View {
    /// Put on a scroll view's content: gives it overlay scrollers.
    public func overlayScrollers() -> some View {
        modifier(OverlayScrolling())
    }
}
