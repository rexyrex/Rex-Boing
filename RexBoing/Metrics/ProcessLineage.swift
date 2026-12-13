import Foundation

/// Finds what a process belongs to by walking up the processes that started
/// it: the rule Mac Studio Project Manager groups memory by, applied to a
/// row of the process table.
///
/// Where the executable lives is not enough. A script a Claude Code session
/// runs is `Python` out of Homebrew's `Python.app`, three processes below
/// the Claude app; a model server is `python3.11` under whichever app
/// bundles it. The trail of parents says which, and the outermost app on it
/// is the one a person would quit.
///
/// Pure: it sees processes only through the two lookups it is given, so the
/// checks can walk synthetic trees.
struct ProcessLineage {
    /// One process on the trail.
    struct Node {
        var pid: Int32
        var parentPID: Int32
        /// The kernel's name for it, or the app's name where LaunchServices
        /// knows the process as an app.
        var name: String
        var path: String?
    }

    /// Any process by pid, or nil when it is gone or unreadable.
    var node: (Int32) -> Node?
    /// The process macOS holds responsible for one, or nil. Asked only where
    /// the parents run out at launchd.
    var responsible: (Int32) -> Int32?
    /// The app's name as LaunchServices gives it, for the pid of an app's
    /// main process. Nil falls back to the bundle's folder name.
    var appName: (Int32) -> String?
    /// A booted simulator's name, from the pid of its `launchd_sim`.
    var simulatorName: (Int32) -> String?
    /// The file name of a bundle's own program (its `CFBundleExecutable`),
    /// or nil when the bundle does not say.
    var bundleExecutable: (String) -> String?

    struct Resolution {
        var parentPID: Int32?
        var owner: ProcessOwner?
        var ancestors: [ProcessAncestor] = []
    }

    /// How far up a trail is followed. Real ones are a handful of processes
    /// deep; the cap is for a table read while it changed.
    static let depth = 24
    /// How many ancestors a row keeps. The owner and the master process are
    /// resolved from the whole trail; this is only what is listed.
    static let listed = 8

    func resolve(pid: Int32) -> Resolution {
        guard let start = node(pid) else { return Resolution() }
        var chain = [start]
        var seen: Set<Int32> = [pid]
        var current = start
        while chain.count < Self.depth {
            var next = current.parentPID
            if next <= 1 {
                // launchd's own child. An XPC service's app, or the session
                // a script detached from, is who macOS holds responsible.
                guard let answerable = responsible(current.pid),
                      answerable > 1, answerable != current.pid
                else { break }
                next = answerable
            }
            guard seen.insert(next).inserted, let parent = node(next) else { break }
            chain.append(parent)
            current = parent
        }

        var result = Resolution()
        result.parentPID = start.parentPID > 0 ? start.parentPID : nil
        result.ancestors = chain.dropFirst().prefix(Self.listed).map {
            ProcessAncestor(pid: $0.pid, name: $0.name)
        }
        result.owner = owner(of: chain)
        return result
    }

    private func owner(of chain: [Node]) -> ProcessOwner? {
        // A simulator first: its two or three hundred processes are one
        // device to a person, whichever app started it.
        if let index = chain.firstIndex(where: { $0.name == "launchd_sim" }) {
            let device = chain[index]
            return ProcessOwner(
                kind: .simulator,
                name: simulatorName(device.pid) ?? "Simulator",
                pid: device.pid,
                via: index > 1 ? master(in: chain[1..<index], outside: nil) : nil)
        }

        // Then the outermost app on the trail: a compiler out of Xcode.app
        // that a terminal's build started belongs to the terminal's work.
        if let index = chain.lastIndex(where: { Self.outermostAppBundle(in: $0.path) != nil }),
           let bundle = Self.outermostAppBundle(in: chain[index].path) {
            let top = chain[index]
            let isMain = isMainExecutable(top.path, of: bundle)
            // The app's own main process needs no owner: its name is the app's.
            if index == 0, isMain { return nil }
            let folder = bundle.split(separator: "/").last.map(String.init) ?? top.name
            let folderName = folder.hasSuffix(".app") ? String(folder.dropLast(4)) : folder
            let name = (isMain ? appName(top.pid) : nil) ?? (folderName.isEmpty ? top.name : folderName)
            return ProcessOwner(
                kind: .app, name: name, pid: isMain ? top.pid : nil, bundlePath: bundle,
                via: index > 1 ? master(in: chain[1..<index], outside: bundle) : nil)
        }

        // No app: the outermost process that started it, shells aside.
        guard chain.count > 1, let top = master(in: chain[1...], outside: nil) else { return nil }
        return ProcessOwner(kind: .process, name: top.name, pid: top.pid)
    }

    /// The outermost process of `ancestors` worth naming as what started the
    /// row's process: not a shell or a wrapper, and not one of the app's own
    /// helpers. A session's root (sshd, tmux) is named only when nothing
    /// under it is.
    private func master(in ancestors: ArraySlice<Node>, outside bundle: String?) -> ProcessAncestor? {
        var session: Node?
        for candidate in ancestors.reversed() {
            if let bundle, let path = candidate.path, path.hasPrefix(bundle + "/") { continue }
            let name = Self.bareName(candidate.name)
            if Self.plumbing.contains(name) { continue }
            if Self.sessionRoots.contains(name) {
                session = session ?? candidate
                continue
            }
            return ProcessAncestor(pid: candidate.pid, name: candidate.name)
        }
        return session.map { ProcessAncestor(pid: $0.pid, name: $0.name) }
    }

    // MARK: - Names

    /// Processes that pass a command along without being what ran it.
    static let plumbing: Set<String> = [
        "launchd", "launchd_sim", "init", "systemd",
        "sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "pwsh", "xonsh", "elvish",
        "login", "sudo", "su", "doas", "env", "nohup", "nice", "time", "timeout", "caffeinate",
        "script", "setsid", "xargs", "arch", "stdbuf", "tini", "dumb-init",
    ]

    /// Where a session starts. Worth naming when nothing more specific is.
    static let sessionRoots: Set<String> = [
        "sshd", "sshd-session", "tmux", "screen", "zellij", "mosh-server", "cron", "crond", "atd",
    ]

    /// A login shell is "-zsh", and tmux's server "tmux: server".
    static func bareName(_ name: String) -> String {
        var name = Substring(name)
        if name.hasPrefix("-") { name = name.dropFirst() }
        if let colon = name.firstIndex(of: ":") { name = name[..<colon] }
        return String(name)
    }

    static func outermostAppBundle(in path: String?) -> String? {
        guard let path else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }),
              index < components.count - 1
        else { return nil }
        return components[...index].joined(separator: "/")
    }

    /// Whether `path` is the bundle's own program rather than a helper or a
    /// tool shipped inside it: `Foo.app/Contents/MacOS/Foo`, or `Foo.app/Foo`
    /// in an iOS-style bundle. A bundle may keep other programs beside its
    /// own (Docker's backend sits in `Contents/MacOS` too), so the bundle's
    /// stated executable decides where it can be read.
    private func isMainExecutable(_ path: String?, of bundle: String) -> Bool {
        guard let path, path.hasPrefix(bundle + "/") else { return false }
        let rest = path.dropFirst(bundle.count + 1).split(separator: "/")
        let inPlace = rest.count == 1
            || (rest.count == 3 && rest[0] == "Contents" && rest[1] == "MacOS")
        guard inPlace, let file = rest.last else { return false }
        guard let stated = bundleExecutable(bundle) else { return true }
        return stated == file
    }
}
