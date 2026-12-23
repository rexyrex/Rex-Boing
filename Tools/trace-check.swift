import AppKit
import QuartzCore

// The gliding graphs, measured rather than looked at: a trace fed a reading
// every half second in an off-screen window, with its presentation layers —
// what is on screen at that instant — drawn into a bitmap and read back.
//
// Compile with RexBoing/UI/Trace.swift; Tools/check.sh trace does.
@main
enum TraceCheck {
    static let size = CGSize(width: 240, height: 60)
    static let slots = 20
    nonisolated(unsafe) static var failures = 0

    static func expect(_ condition: Bool, _ what: String) {
        print("\(condition ? "PASS" : "FAIL")  \(what)")
        if !condition { failures += 1 }
    }

    @MainActor static func pump(_ seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline { RunLoop.main.run(until: min(deadline, Date().addingTimeInterval(0.01))) }
    }

    /// The view as it is now, one number per pixel column: the height of the
    /// topmost painted pixel, in points from the foot.
    @MainActor static func skyline(_ view: NSView, columns: Range<Int>) -> [Double] {
        // Drawn eight times as tall, so half a reading is several pixels.
        let width = Int(size.width), height = Int(size.height) * 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 1, y: 8)
        let layer = view.layer!
        (layer.presentation() ?? layer).render(in: context)
        return columns.map { x in
            for row in 0..<height where pixels[(row * width + x) * 4 + 3] > 110 {
                return Double(height - row) / 8
            }
            return 0
        }
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
            styleMask: .borderless, backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(origin: .zero, size: size))
        content.wantsLayer = true
        window.contentView = content
        let view = TraceNSView(frame: content.bounds)
        content.addSubview(view)
        window.orderFrontRegardless()

        // A ramp: on one, how far the trace has slid can be read off any
        // column's height.
        var next = 0
        var values: [Double] = []
        func feed(still: Bool = false, high: Double = 100) {
            values.append(Double(next % 1000))
            next += 1
            view.show(
                values: values, slots: slots, range: 0...high, accent: .systemBlue, look: .graph,
                still: still, rules: false)
        }
        for _ in 0..<30 { feed() }
        pump(1.2)

        let geometry = TraceGeometry(size: size, slots: slots, look: .graph)
        let column = 100
        /// The reading under the middle column, by the height it is drawn at —
        /// less half the line's own thickness.
        func reading() -> Double {
            (skyline(view, columns: column..<column + 1)[0] - 0.9) / geometry.height(1) * 100
        }
        /// The reading that belongs there once everything has settled.
        func settled() -> Double {
            Double(next - 1) - Double((geometry.rightmost - CGFloat(column) - 0.5) / geometry.step)
        }
        expect(abs(reading() - settled()) < 0.5, "at rest every reading is in its place (\(reading()) for \(settled()))")

        // Warm the pace up, then watch one stretch of readings closely.
        for _ in 0..<5 { feed(); pump(0.5) }
        var track: [(time: Double, reading: Double)] = []
        let began = CACurrentMediaTime()
        for _ in 0..<6 {
            feed()
            let due = CACurrentMediaTime() + 0.5
            while CACurrentMediaTime() < due {
                track.append((CACurrentMediaTime() - began, reading()))
                pump(0.03)
            }
        }
        let steps = zip(track.dropFirst(), track).map { $0.reading - $1.reading }
        expect(steps.allSatisfy { $0 > -0.6 }, "a trace only ever moves to the left (worst step back \(steps.min() ?? 0))")
        expect((steps.max() ?? 9) < 0.75, "and never by a whole reading at once (longest step \(steps.max() ?? 0) readings)")
        let rate = (track.last!.reading - track.first!.reading) / (track.last!.time - track.first!.time)
        expect(abs(rate - 2) < 0.35, "at the pace readings come: \(rate) a second for 2")
        expect(settled() - reading() < 1.6, "never more than a reading and a half behind (\(settled() - reading()))")

        // A new scale: the same readings, half as tall, with no jump.
        pump(1)
        let before = skyline(view, columns: 60..<200)
        view.show(
            values: values, slots: slots, range: 0...200, accent: .systemBlue, look: .graph, still: false, rules: false)
        pump(0.01)
        let started = skyline(view, columns: 60..<200)
        pump(0.6)
        let ended = skyline(view, columns: 60..<200)
        let jump = zip(before, started).map { abs($0 - $1) }.max() ?? 99
        expect(jump < 6, "a change of scale starts from where the trace was (off by \(jump) pt)")
        expect(zip(before, ended).allSatisfy { abs($1 - $0 / 2) < 1.5 }, "and ends on the new one")

        // Under the pointer.
        pump(0.3)
        feed(still: true, high: 200)
        pump(0.02)
        let held = skyline(view, columns: 60..<200)
        pump(0.4)
        expect(held == skyline(view, columns: 60..<200), "held still, a new reading goes straight to its place")

        // Another history altogether.
        view.show(
            values: (0..<30).map { _ in 50 }, slots: slots, range: 0...100, accent: .systemBlue, look: .graph,
            still: false, rules: false)
        pump(0.7)
        expect(
            skyline(view, columns: 60..<200).allSatisfy { abs($0 - geometry.height(0.5)) < 1.5 },
            "another machine's history simply takes its place")

        exit(failures == 0 ? 0 : 1)
    }
}
