import SwiftUI
import AppKit
import QuartzCore

/// One line of text whose digits roll to their new values.
///
/// For the numbers a panel is built around, which change with every reading.
/// SwiftUI has a transition for this, and it is a costly one: it lays the text
/// out and blurs it again for every frame, in the app, and a window with a
/// dozen such numbers spent a fifth of a core on rolling them. Here each digit
/// is a small layer with its picture in it, a change swaps the picture, and
/// Core Animation does the rolling.
public struct RollingText: View {
    public init(
        _ text: String, size: CGFloat, weight: NSFont.Weight = .bold, color: Color = .primary,
        trailing: Bool = false
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
        self.trailing = trailing
    }

    var text: String
    var size: CGFloat
    var weight: NSFont.Weight
    var color: Color
    /// Which edge the text keeps to where it is given more width than it needs.
    var trailing: Bool

    public var body: some View {
        // The text itself, unseen, holds the place: SwiftUI knows when a
        // line of text still fits as it did, and with a platform view of its
        // own size there it laid the whole window out for every reading.
        Text(text)
            .font(Font(RollingTextNSView.font(size: size, weight: weight) as CTFont))
            .lineLimit(1)
            .hidden()
            .overlay {
                RollingTextView(text: text, size: size, weight: weight, color: color, trailing: trailing)
            }
            .accessibilityElement()
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isStaticText)
    }
}

private struct RollingTextView: NSViewRepresentable {
    var text: String
    var size: CGFloat
    var weight: NSFont.Weight
    var color: Color
    var trailing: Bool

    func makeNSView(context: Context) -> RollingTextNSView { RollingTextNSView() }

    func updateNSView(_ view: RollingTextNSView, context: Context) {
        view.show(
            text, size: size, weight: weight, color: NSColor(color), trailing: trailing,
            still: context.environment.accessibilityReduceMotion)
    }
}

final class RollingTextNSView: NSView {
    /// A digit, which rolls on its own, or a run of anything else.
    private struct Piece: Equatable {
        var string: String
        var width: CGFloat
    }

    /// A piece's place in the line. The holder clips what rolls through it.
    private final class Cell {
        let holder = CALayer()
        let glyph = CALayer()
        var string = ""
        var color: CGColor?

        init() {
            holder.masksToBounds = true
            holder.anchorPoint = .zero
            glyph.anchorPoint = .zero
            glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
            holder.addSublayer(glyph)
        }
    }

    private struct Style: Equatable {
        var size: CGFloat = 0
        var weight: NSFont.Weight = .regular
        var color = NSColor.clear
        var trailing = false
    }

    private var text = ""
    private var style = Style()
    private var still = false
    /// Last piece first: a number that gains a digit gains it in front, and
    /// the ones it had stay who they were.
    private var cells: [Cell] = []
    private var drawnWidth: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(
        _ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, trailing: Bool, still: Bool
    ) {
        let next = Style(size: size, weight: weight, color: color, trailing: trailing)
        self.still = still
        guard text != self.text || next != style else { return }
        let rolls = !still && !cells.isEmpty && next.size == style.size && window != nil
        let upwards = (Self.number(text) ?? 0) >= (Self.number(self.text) ?? 0)
        self.text = text
        style = next
        place(rolling: rolls, upwards: upwards)
    }

    override func layout() {
        super.layout()
        guard bounds.width != drawnWidth else { return }
        place(rolling: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    private func redraw() {
        for cell in cells { cell.string = "" }
        place(rolling: false)
    }

    // MARK: Placing

    private func place(rolling: Bool, upwards: Bool = true) {
        guard bounds.width > 0, bounds.height > 0, !text.isEmpty else { return }
        drawnWidth = bounds.width
        // Set smaller where the line is given less room than it needs. A
        // point or two is only the kerning a whole line gets and its pieces
        // don't.
        var font = Self.font(size: style.size, weight: style.weight)
        var pieces = Self.pieces(of: text, font: font)
        let natural = pieces.reduce(0) { $0 + $1.width }
        if natural > bounds.width + 2 {
            font = Self.font(size: (style.size * bounds.width / natural * 2).rounded(.down) / 2, weight: style.weight)
            pieces = Self.pieces(of: text, font: font)
        }
        let total = pieces.reduce(0) { $0 + $1.width }
        let height = ceil(font.ascender - font.descender)
        let scale = window?.backingScaleFactor ?? 2
        var color = CGColor(gray: 0.5, alpha: 1)
        effectiveAppearance.performAsCurrentDrawingAppearance { color = style.color.cgColor }

        CATransaction.begin()
        defer { CATransaction.commit() }
        if rolling {
            CATransaction.setAnimationDuration(0.3)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }

        while cells.count > pieces.count {
            cells.removeLast().holder.removeFromSuperlayer()
        }
        var right = style.trailing ? bounds.width : total
        for (index, piece) in pieces.reversed().enumerated() {
            let isNew = index == cells.count
            if isNew {
                let cell = Cell()
                layer?.addSublayer(cell.holder)
                cells.append(cell)
            }
            let cell = cells[index]
            right -= piece.width
            let frame = CGRect(x: right, y: (bounds.height - height) / 2, width: piece.width, height: height)
            // On the pixel grid, so the digits are as sharp as text.
            let origin = CGPoint(
                x: (frame.minX * scale).rounded() / scale, y: (frame.minY * scale).rounded() / scale)
            if isNew {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
            }
            cell.holder.position = origin
            cell.holder.bounds = CGRect(origin: .zero, size: CGSize(width: ceil(frame.width) + 1, height: height))
            if isNew { CATransaction.commit() }

            guard cell.string != piece.string || !rolling || cell.glyph.contentsScale != scale
                || cell.color != color
            else { continue }
            let changed = cell.string != piece.string
            cell.string = piece.string
            cell.color = color
            cell.glyph.contentsScale = scale
            cell.glyph.frame = cell.holder.bounds
            cell.glyph.contents = GlyphCache.shared.image(
                piece.string, font: font, color: color, size: cell.holder.bounds.size, scale: scale)
            guard rolling, changed else { continue }
            let roll = CATransition()
            roll.type = .push
            roll.subtype = upwards ? .fromBottom : .fromTop
            roll.duration = 0.3
            roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.25, 1)
            roll.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            cell.glyph.add(roll, forKey: "roll")
        }
    }

    // MARK: Measuring

    private static func number(_ text: String) -> Double? {
        Double(text.prefix { $0.isNumber || $0 == "." })
    }

    private static func pieces(of text: String, font: NSFont) -> [Piece] {
        var strings: [String] = []
        var lastWasDigit = true
        for character in text {
            let isDigit = character.isASCII && character.isNumber
            if isDigit || lastWasDigit || strings.isEmpty {
                strings.append(String(character))
            } else {
                strings[strings.count - 1].append(character)
            }
            lastWasDigit = isDigit
        }
        return strings.map { Piece(string: $0, width: width(of: $0, font: font)) }
    }

    private struct Measured: Hashable {
        var string: String
        var font: ObjectIdentifier
    }

    private static var widths: [Measured: CGFloat] = [:]

    private static func width(of string: String, font: NSFont) -> CGFloat {
        let key = Measured(string: string, font: ObjectIdentifier(font))
        if let known = widths[key] { return known }
        let width = (string as NSString).size(withAttributes: [.font: font]).width
        widths[key] = width
        return width
    }

    private static var fonts: [String: NSFont] = [:]

    /// The headline numbers' face: rounded, with digits all of one width.
    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = "\(size) \(weight.rawValue)"
        if let known = fonts[key] { return known }
        let plain = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let font = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
        if fonts.count > 64 {
            fonts.removeAll()
            // Kept by the font's identity, which another may take over.
            widths.removeAll()
        }
        fonts[key] = font
        return font
    }
}

/// The digits' pictures. There are ten of them, in a handful of sizes and
/// colours, and every number on show is made of the same ones.
@MainActor
private final class GlyphCache {
    static let shared = GlyphCache()

    private struct Key: Hashable {
        var string: String
        var font: String
        var points: CGFloat
        var color: CGColor
        var size: CGSize
        var scale: CGFloat
    }

    private var images: [Key: CGImage] = [:]

    func image(_ string: String, font: NSFont, color: CGColor, size: CGSize, scale: CGFloat) -> CGImage? {
        let key = Key(
            string: string, font: font.fontName, points: font.pointSize, color: color, size: size, scale: scale)
        if let known = images[key] { return known }
        guard let context = CGContext(
            data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: string, attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .labelColor]))
        context.textPosition = CGPoint(x: 0, y: -font.descender)
        CTLineDraw(line, context)
        let image = context.makeImage()
        if images.count > 512 { images.removeAll() }
        images[key] = image
        return image
    }
}
