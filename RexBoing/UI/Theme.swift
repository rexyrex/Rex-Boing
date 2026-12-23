import SwiftUI
import AppKit

/// How alarming a value is. Drives the colour ramp everywhere — menu bar
/// readouts, gauge rings, sparklines — so a glance reads the same in every
/// part of the app.
public enum Severity: Sendable {
    case calm
    case elevated
    case high
    case critical

    public var swiftUIColor: Color {
        switch self {
        case .calm: return Palette.calm
        case .elevated: return Palette.elevated
        case .high: return Palette.high
        case .critical: return Palette.critical
        }
    }

    /// `nil` for `.calm`, so the menu bar leaves ordinary values in the default
    /// label colour instead of painting everything green.
    ///
    /// Bridged once and held, both to avoid rebuilding an `NSColor` for every
    /// readout on every sample and so that two cells with the same severity
    /// compare equal — the menu bar's frame cache uses cell equality to decide
    /// whether anything needs redrawing.
    public var color: NSColor? {
        switch self {
        case .calm: return nil
        case .elevated: return Self.elevatedColor
        case .high: return Self.highColor
        case .critical: return Self.criticalColor
        }
    }

    private static let elevatedColor = menuBarInk(
        dark: Palette.elevated, light: NSColor(srgbRed: 0.72, green: 0.50, blue: 0.00, alpha: 1))
    private static let highColor = menuBarInk(
        dark: Palette.high, light: NSColor(srgbRed: 0.85, green: 0.36, blue: 0.00, alpha: 1))
    private static let criticalColor = menuBarInk(
        dark: Palette.critical, light: NSColor(srgbRed: 0.85, green: 0.15, blue: 0.15, alpha: 1))

    /// The palette is tuned for a dark bar. On a light one its yellow and
    /// orange fall under 2:1 against the bar, and a warning that cannot be
    /// read is no warning; the aqua variants are the same hues darkened past
    /// 3:1 on white. Dynamic, so the ink follows the button's appearance at
    /// the moment the readout is drawn — and still one instance per severity.
    private static func menuBarInk(dark: Color, light: NSColor) -> NSColor {
        let darkInk = NSColor(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkInk : light
        }
    }

    public static func load(_ fraction: Double) -> Severity {
        switch fraction {
        case ..<0.6: return .calm
        case ..<0.8: return .elevated
        case ..<0.93: return .high
        default: return .critical
        }
    }

    /// Thresholds sized for Apple silicon, which idles warm and sustains into
    /// the 90s under load without anything being wrong.
    public static func temperature(_ celsius: Double) -> Severity {
        switch celsius {
        case ..<70: return .calm
        case ..<85: return .elevated
        case ..<95: return .high
        default: return .critical
        }
    }

    public static func memory(_ level: MemoryPressureLevel) -> Severity {
        switch level {
        case .normal: return .calm
        case .warning: return .high
        case .critical: return .critical
        }
    }

    public static func thermal(_ state: ProcessInfo.ThermalState) -> Severity {
        switch state {
        case .nominal: return .calm
        case .fair: return .elevated
        case .serious: return .high
        case .critical: return .critical
        @unknown default: return .calm
        }
    }
}

public enum Palette {
    // Subsystem accents. Each subsystem keeps its hue across the gauge, the
    // sparkline and the section header so the eye can track one metric down
    // the panel without re-reading labels.
    public static let cpu = Color(red: 0.28, green: 0.62, blue: 1.00)
    public static let gpu = Color(red: 0.72, green: 0.45, blue: 1.00)
    public static let memory = Color(red: 0.25, green: 0.80, blue: 0.60)
    public static let swap = Color(red: 1.00, green: 0.72, blue: 0.28)
    public static let thermal = Color(red: 1.00, green: 0.50, blue: 0.32)
    public static let power = Color(red: 1.00, green: 0.85, blue: 0.30)
    public static let network = Color(red: 0.30, green: 0.80, blue: 0.85)
    public static let disk = Color(red: 0.55, green: 0.60, blue: 0.95)
    public static let battery = Color(red: 0.45, green: 0.85, blue: 0.45)

    public static let calm = Color(red: 0.36, green: 0.78, blue: 0.52)
    public static let elevated = Color(red: 0.95, green: 0.76, blue: 0.28)
    public static let high = Color(red: 0.98, green: 0.56, blue: 0.24)
    public static let critical = Color(red: 0.96, green: 0.36, blue: 0.36)

    public static let cardBackground = Color.primary.opacity(0.045)
    public static let cardStroke = Color.primary.opacity(0.07)
    public static let trackBackground = Color.primary.opacity(0.09)

    /// Ink for the sparkline's hover crosshair and readout. Opaque and opposite
    /// the trace in tone, because it is drawn over a solid block of accent — a
    /// translucent marker would take the accent's colour and disappear into it.
    public static let graphMarker = Color(nsColor: .textBackgroundColor)
}

extension ProcessMetric {
    /// The subsystem hue this metric shares with its card and its graph, so a
    /// process list ranked by GPU reads as the same thing as the GPU trace.
    public var accent: Color {
        switch self {
        case .cpu: return Palette.cpu
        case .memory: return Palette.memory
        case .gpu: return Palette.gpu
        case .energy: return Palette.power
        case .disk: return Palette.disk
        }
    }
}

// MARK: - Visualiser ink

/// The visualiser's colour, as a function of load.
///
/// The rex reads like a traffic light: green while the Mac has room to spare,
/// orange when it is working hard, red when it is flat out. Below the warning
/// threshold the field keeps the caller's resting colour — `rest`, green, in
/// the menu bar; the bar's own label colour when Monochrome asks for one — and
/// says everything else about the machine through pace alone.
///
/// Above the threshold the ramp is continuous rather than stepped, because the
/// load under it glides between samples and a colour that popped from green to
/// orange at exactly seventy percent would flicker across the line all
/// afternoon. The resting colour fades into orange over the first ten points,
/// so the field is unmistakably orange by eighty, and the remaining twenty
/// deepen it to red. Green, orange and red sit in a row around the hue wheel,
/// so a straight component blend between them passes through olive and amber,
/// never through a dead grey.
///
/// The ramp itself takes its foot from the caller rather than owning it, so
/// the one function serves the green rex and the monochrome one alike.
public enum LoadInk {
    /// The load below which the field is drawn in the resting colour, untouched.
    public static let threshold = 0.70

    /// The rex at rest: green. Dynamic, like the readouts' warning tints,
    /// because the palette's green is tuned for a dark bar and falls under 3:1
    /// against a light one. The status item resolves it inside its button's
    /// appearance and hands the result to `color(forLoad:neutral:)`.
    public static let rest = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? restOnDark : restOnLight
    }

    private static let restOnDark = NSColor(Palette.calm)
    private static let restOnLight = NSColor(srgbRed: 0.11, green: 0.56, blue: 0.28, alpha: 1)

    /// Hue stops above the threshold, ascending. The threshold stop is the
    /// neutral passed in.
    ///
    /// Resolved to components once. These feed a per-frame path, and
    /// `NSColor(Color:)` followed by a colour-space conversion is far too much
    /// work to repeat at that rate.
    private static let stops: [(load: Double, rgb: RGB)] = [
        (0.80, RGB(Palette.high)),
        (1.00, RGB(Palette.critical)),
    ]

    private struct RGB {
        var red: CGFloat
        var green: CGFloat
        var blue: CGFloat

        init(red: CGFloat, green: CGFloat, blue: CGFloat) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        init(_ color: Color) {
            self.init(NSColor(color))
        }

        init(_ color: NSColor) {
            // The fallback must itself be an RGB-space colour: the component
            // accessors raise for anything else, and `.white` is in gray space.
            let rgb = color.usingColorSpace(.deviceRGB)
                ?? NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
            red = rgb.redComponent
            green = rgb.greenComponent
            blue = rgb.blueComponent
        }
    }

    /// - Parameters:
    ///   - load: 0...1, expected already smoothed.
    ///   - neutral: the colour at rest and everywhere below `threshold`:
    ///     `rest` for the green rex, the label colour for a monochrome one.
    ///     Expected already resolved against the appearance it will be drawn
    ///     in — this does pure component maths and cannot resolve a dynamic
    ///     colour itself.
    /// - Returns: an opaque colour. The caller applies the label colour's own
    ///   transparency to the layer instead, so overlapping strokes do not
    ///   compound at every crossing. Below the threshold this is the neutral
    ///   object itself, not a copy through RGB space, so a monochrome field
    ///   matches the readouts beside it to the bit.
    public static func color(forLoad load: Double, neutral: NSColor) -> NSColor {
        let clamped = min(1, max(0, load))
        guard clamped > threshold else { return neutral }

        var lowLoad = threshold
        var low = RGB(neutral)
        for stop in stops {
            guard clamped > stop.load else {
                let span = stop.load - lowLoad
                let t = span > 0 ? (clamped - lowLoad) / span : 0
                return NSColor(
                    deviceRed: lerp(low.red, stop.rgb.red, t),
                    green: lerp(low.green, stop.rgb.green, t),
                    blue: lerp(low.blue, stop.rgb.blue, t),
                    alpha: 1)
            }
            lowLoad = stop.load
            low = stop.rgb
        }

        return NSColor(deviceRed: low.red, green: low.green, blue: low.blue, alpha: 1)
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat {
        a + (b - a) * CGFloat(t)
    }
}

public enum Metrics {
    /// Sized for the headline cards to sit two abreast. Each column keeps
    /// about 242 points of content, which is the narrowest a four-tile stat
    /// row — the thermal card's CPU/GPU/Peak/Battery run — reads at without
    /// the values crowding their labels.
    public static let dashboardWidth: CGFloat = 560
    public static let cardCorner: CGFloat = 11
    public static let cardPadding: CGFloat = 11
    public static let sectionSpacing: CGFloat = 9

    /// The panel's preferred height, clipped to what the screen can actually
    /// show. A popover taller than the display does not scroll — it is simply
    /// cut off, taking the lower cards with it, which is easy to miss on a
    /// 13-inch machine with a tall menu bar.
    ///
    /// Takes the screen the popover will open on: the status item is drawn on
    /// every display, and `NSScreen.main` is whichever one holds the key
    /// window — rarely the one that was clicked, for an accessory app.
    @MainActor
    public static func dashboardHeight(on screen: NSScreen?) -> CGFloat {
        let available = (screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        return min(640, max(360, available - 40))
    }
}

// MARK: - Surface

/// Where the cards are being shown, and so how much room they may take.
///
/// The popover is a glance: summaries, with the detail folded behind a
/// disclosure, at the small sizes a 560-point panel needs. A window is
/// somewhere to stay — the Monitor window in Rex Boing, a server's window in
/// Rex Boing Remote — so there the cards open their detail, draw taller
/// graphs and set their type a step larger. One environment value rather
/// than a parameter on every card, for the reason `inspectGraph` is one.
public enum DashboardStyle: Sendable, Equatable {
    case popover
    case window

    public var isWindow: Bool { self == .window }

    /// Type and the fixed widths measured for it, snapped to half points so
    /// text still lands on the pixel grid at 2×.
    public func scaled(_ points: CGFloat) -> CGFloat {
        guard isWindow else { return points }
        return (points * 1.12 * 2).rounded() / 2
    }

    /// A graph's height. A window has the room to show a trace's shape, not
    /// only its direction.
    public func graph(_ height: CGFloat) -> CGFloat {
        isWindow ? (height * 1.75).rounded() : height
    }

    public var cardPadding: CGFloat { isWindow ? 14 : Metrics.cardPadding }
    public var cardCorner: CGFloat { isWindow ? 13 : Metrics.cardCorner }
    public var sectionSpacing: CGFloat { isWindow ? 12 : Metrics.sectionSpacing }
}

private struct DashboardStyleKey: EnvironmentKey {
    public static let defaultValue = DashboardStyle.popover
}

extension EnvironmentValues {
    public var dashboardStyle: DashboardStyle {
        get { self[DashboardStyleKey.self] }
        set { self[DashboardStyleKey.self] = newValue }
    }
}

/// System type at a size that follows `DashboardStyle`.
private struct DashFont: ViewModifier {
    @Environment(\.dashboardStyle) private var style

    var size: CGFloat
    var weight: Font.Weight
    var design: Font.Design

    func body(content: Content) -> some View {
        content.font(.system(size: style.scaled(size), weight: weight, design: design))
    }
}

/// A fixed size that follows `DashboardStyle`, for the icons and columns
/// measured against the type beside them.
private struct DashFrame: ViewModifier {
    @Environment(\.dashboardStyle) private var style

    var width: CGFloat?
    var height: CGFloat?
    var alignment: Alignment

    func body(content: Content) -> some View {
        content.frame(
            width: width.map(style.scaled), height: height.map(style.scaled),
            alignment: alignment)
    }
}

extension View {
    /// `.font(.system(size:weight:design:))`, a step larger in a window.
    public func dashFont(
        _ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default
    ) -> some View {
        modifier(DashFont(size: size, weight: weight, design: design))
    }

    /// `.frame(width:height:alignment:)`, a step larger in a window.
    public func dashFrame(
        width: CGFloat? = nil, height: CGFloat? = nil, alignment: Alignment = .center
    ) -> some View {
        modifier(DashFrame(width: width, height: height, alignment: alignment))
    }
}

// MARK: - Shared text styles

extension View {
    /// Small uppercase section label.
    public func sectionCaption() -> some View {
        dashFont(9.5, weight: .semibold)
            .kerning(0.6)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    /// Numeric readout. Monospaced digits stop values jittering as they change.
    public func metricValue(size: CGFloat = 12, weight: Font.Weight = .medium) -> some View {
        dashFont(size, weight: weight, design: .rounded)
            .monospacedDigit()
    }

    public func metricLabel() -> some View {
        dashFont(10.5)
            .foregroundStyle(.secondary)
    }
}

/// Rounded container used for every section of the dashboard.
public struct Card<Content: View>: View {
    public init(
        accent: Color, title: String, symbol: String,
        trailing: String? = nil, headline: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.accent = accent
        self.title = title
        self.symbol = symbol
        self.trailing = trailing
        self.headline = headline
        self.content = content()
    }

    public var accent: Color
    public var title: String
    public var symbol: String
    public var trailing: String?
    /// The one number the card exists to report, drawn large and in the card's
    /// own hue on a tinted chip.
    ///
    /// This is where the headline gauges went. A ring is a lot of pixels spent
    /// restating a number that is also printed inside it, next to a graph of
    /// the same series — so the number moved to the card it belongs to and got
    /// big enough to read from across the desk.
    public var headline: String?
    @ViewBuilder public var content: Content

    @Environment(\.dashboardStyle) private var style

    public var body: some View {
        VStack(alignment: .leading, spacing: style.isWindow ? 10 : 8) {
            HStack(spacing: 6) {
                // The symbol on a chip of its own hue, the same tint the
                // headline sits on at the other end of the row: the two
                // bracket the title, and a column of cards reads as a column
                // of coloured tabs rather than of small grey words.
                Image(systemName: symbol)
                    .dashFont(9.5, weight: .semibold)
                    .foregroundStyle(accent)
                    .dashFrame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(accent.opacity(0.16)))
                    .accessibilityHidden(true)
                Text(title).sectionCaption()
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                if let trailing {
                    // One line, shrinking before it wraps: "11.36 GB of
                    // 62.12 GB" beside a headline is the widest this row
                    // gets, and two lines of it pushed the whole card down.
                    Text(trailing)
                        .dashFont(10, weight: .medium)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                if let headline {
                    RollingText(headline, size: style.scaled(15), color: accent, trailing: true)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous).fill(accent.opacity(0.16)))
                }
            }
            content
        }
        // Fills whatever cell the layout hands it, content pinned to the top.
        // Alone on a row this resolves to the natural size it always had; in
        // a paired row it is what lets the shorter card's background run the
        // full height of its neighbour instead of stopping partway down.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(style.cardPadding)
        .background(CardGround(accent: accent, corner: style.cardCorner))
    }
}

/// What a card or a tile stands on: the panel's own tint, a breath of the
/// subsystem's hue let into the top of it, and an edge that catches a little
/// more light above than below.
public struct CardGround: View {
    public init(accent: Color, corner: CGFloat, highlighted: Bool = false) {
        self.accent = accent
        self.corner = corner
        self.highlighted = highlighted
    }

    public var accent: Color
    public var corner: CGFloat
    /// Under the pointer, for one that opens something.
    public var highlighted: Bool

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape.fill(Palette.cardBackground)
            .overlay(shape.fill(LinearGradient(
                stops: [
                    .init(color: accent.opacity(highlighted ? 0.13 : 0.07), location: 0),
                    .init(color: accent.opacity(0), location: 0.55),
                ],
                startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(
                highlighted
                    ? AnyShapeStyle(accent.opacity(0.55))
                    : AnyShapeStyle(LinearGradient(
                        colors: [Color.primary.opacity(0.12), Color.primary.opacity(0.05)],
                        startPoint: .top, endPoint: .bottom)),
                lineWidth: 1))
            .animation(.easeOut(duration: 0.16), value: highlighted)
    }
}
