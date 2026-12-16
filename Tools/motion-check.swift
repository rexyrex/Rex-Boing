import AppKit

// Exercise the same transitions at the lowest and highest supported
// frame budgets, especially spikes that reverse during a stunt.
@main
enum MotionCheck {
    static func main() {
        let gates: [(Visualizer, Double, Double)] = [
            (.boing, 0.15, 0.70), (.shred, 0.30, 0.70), (.rocket, 0.24, 0.71),
            (.skip, 0, 0.70), (.bungee, 0.55, 0.71), (.achoo, 0.54, 0.75),
            (.ninja, 0.33, 0.70), (.surf, 0.35, 0.70)
        ]
        for (character, launch, threshold) in gates {
            for budget in [11, 18, 26] {
                for startingHigh in [false, true] {
                    var motion = Visualizer.Motion()
                    let load = threshold + (startingHigh ? 0.001 : -0.001)
                    let changed = 2 * threshold - load
                    let first = launch + 0.001
                    motion.advance(character, time: first, load: load)
                    for i in 1..<budget {
                        motion.advance(character, time: first + Double(i) / Double(budget), load: changed)
                        precondition(motion.trick == startingHigh, "Interrupted \(character.name) at frame \(i)")
                    }
                    motion.advance(character, time: first + 1, load: changed)
                    precondition(motion.trick != startingHigh, "Missed \(character.name) launch")
                    motion.advance(character, time: first, load: load)
                    precondition(motion.trick == startingHigh, "Rewind kept stale decision")
                }
            }
        }
        var motion = Visualizer.Motion()
        motion.advance(.rex, time: 100_000, load: 0.1)
        let start = motion.ground
        motion.advance(.rex, time: 100_000, load: 0.94)
        precondition(motion.ground == start, "Changing load moved a planted foot")
        motion.advance(.rex, time: 100_000.01, load: 0.94)
        let distance = (motion.ground - start + 1).truncatingRemainder(dividingBy: 1)
        precondition(distance > 0 && distance < 0.012)
        motion.advance(.boing, time: 100_000.02, load: 0.3)
        precondition(!motion.trick, "Switching character kept stale decision")
        print("PASS: stunts commit once per move, runner advances with its feet")
    }
}
