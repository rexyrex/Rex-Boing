import Foundation

// swiftc -O -o /tmp/rexboing-lineage-check RexBoing/Metrics/Snapshot.swift \
//   RexBoing/Metrics/Wire.swift RexBoing/Metrics/Format.swift \
//   RexBoing/Metrics/ProcessLineage.swift Tools/lineage-check.swift
//
// What a process row says it belongs to, against process trees as this Mac
// really grows them: a script under a Claude Code session, a model server
// inside its app, an XPC service whose only tie to its app is who macOS
// holds responsible, a simulator's processes, a compiler under a terminal.
@main
struct LineageCheck {
    static var failures = 0

    static func check(_ condition: Bool, _ message: String) {
        print("\(condition ? "PASS" : "FAIL")  \(message)")
        if !condition { failures += 1 }
    }

    /// A process table: pid → (parent, name, path).
    struct Table {
        var nodes: [Int32: ProcessLineage.Node] = [:]
        var responsible: [Int32: Int32] = [:]
        var apps: [Int32: String] = [:]
        var simulators: [Int32: String] = [:]
        var executables: [String: String] = [:]

        mutating func add(_ pid: Int32, _ parent: Int32, _ name: String, _ path: String? = nil) {
            nodes[pid] = ProcessLineage.Node(pid: pid, parentPID: parent, name: name, path: path)
        }

        func resolve(_ pid: Int32) -> ProcessLineage.Resolution {
            ProcessLineage(
                node: { nodes[$0] },
                responsible: { responsible[$0] },
                appName: { apps[$0] },
                simulatorName: { simulators[$0] },
                bundleExecutable: { executables[$0] }
            ).resolve(pid: pid)
        }

        /// The label a row named as the process is would show.
        func label(_ pid: Int32) -> String? {
            let resolution = resolve(pid)
            var row = ProcessRow(pid: pid, name: nodes[pid]?.name ?? "?")
            row.owner = resolution.owner
            return row.ownerLabel
        }
    }

    static func main() {
        var table = Table()
        table.add(1, 0, "launchd", "/sbin/launchd")

        // The Claude app, a Claude Code session under it, and a script the
        // session runs from a shell.
        table.add(100, 1, "Claude", "/Applications/Claude.app/Contents/MacOS/Claude")
        table.apps[100] = "Claude"
        table.add(101, 100, "disclaimer", "/Applications/Claude.app/Contents/Helpers/disclaimer")
        table.add(102, 101, "claude",
                  "/Users/a/Library/Application Support/Claude/claude-code/2.1/claude.app/Contents/MacOS/claude")
        table.add(103, 102, "zsh", "/bin/zsh")
        table.add(104, 103, "Python",
                  "/opt/homebrew/Cellar/python@3.14/3.14.1/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python")
        table.add(105, 100, "Claude Helper",
                  "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper")

        let script = table.resolve(104)
        check(script.owner?.kind == .app && script.owner?.name == "Claude" && script.owner?.pid == 100,
              "a script under a Claude Code session belongs to the Claude app, not to Python.app")
        check(script.owner?.bundlePath == "/Applications/Claude.app", "the owner carries its bundle for the icon")
        check(script.owner?.via == ProcessAncestor(pid: 102, name: "claude"),
              "the master process is the session, past the shell and the app's own helper")
        check(script.parentPID == 103 && script.ancestors.map(\.pid) == [103, 102, 101, 100],
              "ancestors are listed nearest first, up to the app")
        check(table.label(104) == "Claude › claude", "the row reads Claude › claude")
        check(table.label(102) == "Claude", "the session itself reads Claude: it is not the app's main process")
        check(table.resolve(100).owner == nil, "an app's main process has no owner")
        check(table.label(105) == "Claude" && table.resolve(105).owner?.via == nil,
              "a helper inside the bundle belongs to the app, with no master between")

        // The script outlives its shell: launchd adopts it, and the session
        // macOS holds responsible picks the trail up.
        table.add(110, 1, "Python",
                  "/opt/homebrew/Cellar/python@3.14/3.14.1/Frameworks/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python")
        table.responsible[110] = 102
        check(table.label(110) == "Claude › claude", "an orphan is traced through its responsible process")
        table.responsible[110] = 110
        check(table.resolve(110).owner == nil, "responsible for itself, with launchd above, it has no owner")

        // A model server out of its app's bundle, renamed by the server.
        table.add(200, 1, "oMLX", "/Applications/oMLX.app/Contents/MacOS/oMLX")
        table.apps[200] = "oMLX"
        table.add(201, 200, "omlx-server",
                  "/Applications/oMLX.app/Contents/Resources/Python/cpython-3.11/bin/python3.11")
        check(table.label(201) == "oMLX", "a model server names the app that runs it")

        // An app whose folder is not its name, and a bundle that keeps a
        // second program beside its own.
        table.add(210, 1, "Code", "/Applications/Visual Studio Code.app/Contents/MacOS/Electron")
        table.apps[210] = "Code"
        table.add(211, 210, "node", "/opt/homebrew/bin/node")
        check(table.label(211) == "Code", "the app's own name wins over its folder's")
        table.add(220, 1, "com.docker.backend", "/Applications/Docker.app/Contents/MacOS/com.docker.backend")
        table.executables["/Applications/Docker.app"] = "Docker Desktop"
        check(table.label(220) == "Docker",
              "a second program in Contents/MacOS is not the app's main process")
        table.executables["/Applications/Docker.app"] = "com.docker.backend"
        check(table.resolve(220).owner == nil, "the bundle's stated executable is")

        // An XPC service: launchd's child, tied to its app by responsibility.
        table.add(300, 1, "Safari", "/Applications/Safari.app/Contents/MacOS/Safari")
        table.apps[300] = "Safari"
        table.add(301, 1, "com.apple.WebKit.WebContent",
                  "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent")
        table.responsible[301] = 300
        check(table.label(301) == "Safari", "an XPC service names the app responsible for it")

        // A simulator: every process under its launchd_sim is the device's.
        table.add(400, 1, "launchd_sim",
                  "/Library/Developer/CoreSimulator/Volumes/iOS/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot/sbin/launchd_sim")
        table.simulators[400] = "iPhone 18 Pro"
        table.add(401, 400, "Runner",
                  "/Users/a/Library/Developer/CoreSimulator/Devices/95D126F9-068B-4E95-B587-1BC20701F7C3/data/Containers/Bundle/Application/B9F7/Runner.app/Runner")
        table.add(402, 400, "logd",
                  "/Library/Developer/CoreSimulator/Volumes/iOS/Runtimes/iOS 27.2.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/logd")
        let simulated = table.resolve(401)
        check(simulated.owner?.kind == .simulator && simulated.owner?.name == "iPhone 18 Pro"
                && simulated.owner?.pid == 400,
              "an app in a simulator belongs to the device, not to its own bundle")
        check(table.label(402) == "iPhone 18 Pro", "so does a daemon of the simulator's")
        table.simulators[400] = nil
        check(table.label(402) == "Simulator", "a device whose name cannot be read is still a simulator")

        // A build in a terminal: the terminal, then the build, not the shells.
        table.add(500, 1, "Terminal", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        table.apps[500] = "Terminal"
        table.add(501, 500, "login", "/usr/bin/login")
        table.add(502, 501, "-zsh", "/bin/zsh")
        table.add(503, 502, "make", "/usr/bin/make")
        table.add(504, 503, "sh", "/bin/sh")
        table.add(505, 504, "clang", "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang")
        check(table.label(505) == "Terminal › make",
              "a compiler out of Xcode.app that a terminal's make started reads Terminal › make")
        check(table.label(503) == "Terminal", "make itself reads Terminal")
        check(table.label(502) == "Terminal", "and so does the shell")

        // No app at all: a daemon and its workers, a job over SSH.
        table.add(600, 1, "ollama", "/opt/homebrew/bin/ollama")
        table.add(601, 600, "ollama", "/opt/homebrew/bin/ollama")
        table.add(602, 600, "llama-server", "/opt/homebrew/lib/ollama/llama-server")
        let runner = table.resolve(602)
        check(runner.owner?.kind == .process && runner.owner?.name == "ollama" && runner.owner?.pid == 600,
              "without an app, the owner is the outermost process that started it")
        check(table.label(602) == "ollama", "a runner names its server")
        check(table.resolve(601).owner?.pid == 600 && table.label(601) == nil,
              "an owner of the same name is kept but adds nothing to the row")
        check(table.resolve(600).owner == nil && table.resolve(600).parentPID == 1,
              "launchd's own child has no owner, and its parent is still told")

        table.add(700, 1, "sshd", "/usr/sbin/sshd")
        table.add(701, 700, "sshd-session", "/usr/libexec/sshd-session")
        table.add(702, 701, "-zsh", "/bin/zsh")
        table.add(703, 702, "sudo", "/usr/bin/sudo")
        table.add(704, 703, "rsync", "/usr/bin/rsync")
        table.add(705, 704, "rsync", "/usr/bin/rsync")
        check(table.resolve(705).owner?.pid == 704, "under SSH, the command is the owner, not the session")
        check(table.label(704) == "sshd", "the command itself is traced to the session it came in on")
        check(table.resolve(702).owner?.name == "sshd", "and so is the shell")
        table.add(710, 1, "tmux: server", "/opt/homebrew/bin/tmux")
        table.add(711, 710, "fish", "/opt/homebrew/bin/fish")
        table.add(712, 711, "htop", "/opt/homebrew/bin/htop")
        check(table.label(712) == "tmux: server", "tmux's server counts as a session root")

        // Trees read while they change.
        table.add(800, 801, "a", nil)
        table.add(801, 800, "b", nil)
        check(table.resolve(800).ancestors.map(\.pid) == [801], "a cycle ends where it closes")
        table.add(810, 9999, "c", nil)
        check(table.resolve(810).ancestors.isEmpty && table.resolve(810).parentPID == 9999,
              "a parent that is gone ends the trail and is still told")
        check(table.resolve(4242).owner == nil && table.resolve(4242).parentPID == nil,
              "a process that is gone resolves to nothing")
        var pid: Int32 = 900
        table.add(pid, 1, "root", nil)
        for _ in 0..<40 {
            table.add(pid + 1, pid, "level", nil)
            pid += 1
        }
        let deep = table.resolve(pid)
        check(deep.ancestors.count == ProcessLineage.listed, "a deep trail lists only its nearest ancestors")

        check(ProcessLineage.bareName("-zsh") == "zsh" && ProcessLineage.bareName("tmux: server") == "tmux",
              "login shells and titled servers are known by their bare names")
        check(ProcessLineage.outermostAppBundle(in: "/Applications/Foo.app") == nil
                && ProcessLineage.outermostAppBundle(in: "/Applications/Foo.app/Contents/MacOS/Foo") == "/Applications/Foo.app",
              "a path is in a bundle only below it")

        var same = ProcessRow(pid: 1, name: "ollama")
        same.owner = ProcessOwner(kind: .app, name: "Ollama", via: ProcessAncestor(pid: 2, name: "ollama"))
        check(same.ownerLabel == "Ollama" && same.ownerSentence == "in Ollama, started by ollama",
              "a master of the row's own name is left out of the label, not out of the sentence")

        print(failures == 0 ? "\nAll lineage checks passed." : "\n\(failures) lineage check(s) FAILED.")
        exit(failures == 0 ? 0 : 1)
    }
}
