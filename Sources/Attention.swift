import Cocoa

/// What should catch your eye on the bar beyond a session's own state:
/// - a question or next-step box waiting for your answer,
/// - a session that finished while you were elsewhere, until you look at it in the Claude app,
/// - PC sessions while Tailscale or the PC is offline (their state would only be stale),
/// - a session that says it's working but has been quiet for a long time.
final class Attention {
    enum Look: Equatable { case none, asks(PendingPrompt), unseen, offline(String), quiet }

    static let quietAfter = 10 * 60.0
    private let launchedAt = Date().timeIntervalSince1970
    private(set) var seenAt: [String: Double] = [:]
    /// Prompts answered from the bar: hidden at once, before the transcript catches up.
    var answered: Set<String> = []
    private(set) var tailscaleUp = true
    private(set) var pcOnline = true
    private var lastNetCheck = 0.0, checking = false
    private let queue = DispatchQueue(label: "com.touchbarclaude.attention", qos: .utility)

    /// Every tick. Sessions you can see count as seen: the Claude app in front with the session in
    /// one of its panes (every session, when the app's layout can't be read).
    func update(_ sessions: [StatusModel.Session], visible: Set<String>?, remote: Bool) {
        let now = Date().timeIntervalSince1970
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop" {
            for s in sessions where visible?.contains(s.id) ?? true { seenAt[s.id] = now }
        }
        if remote, now - lastNetCheck > 10, !checking { checkNetwork(now) }
        if !remote { tailscaleUp = true; pcOnline = true }
    }

    func markSeen(_ sid: String) { seenAt[sid] = Date().timeIntervalSince1970 }

    /// Finished after you last looked. Sessions already finished when the app started count as seen.
    func unseen(_ s: StatusModel.Session) -> Bool {
        s.state == "done" && s.since > max(seenAt[s.id] ?? 0, launchedAt)
    }

    /// Why PC sessions can't report right now, if they can't.
    var offlineReason: String? {
        if !tailscaleUp { return "Tailscale is off" }
        if !pcOnline { return "PC is offline" }
        return nil
    }

    /// Whether this Mac is on the tailnet and the PC (by the address its events come from) is online.
    private func checkNetwork(_ now: Double) {
        checking = true
        lastNetCheck = now
        let pc = RemoteServer.pcAddress
        queue.async { [weak self] in
            var up = RemoteServer.tailscaleIP() != nil, online = true
            if up, let status = Self.tailscaleStatus() {
                up = status["BackendState"] as? String == "Running"
                if let pc, let peers = status["Peer"] as? [String: Any] {
                    for case let p as [String: Any] in peers.values where (p["TailscaleIPs"] as? [String])?.contains(pc) == true {
                        online = p["Online"] as? Bool ?? true
                    }
                }
            }
            DispatchQueue.main.async { self?.tailscaleUp = up; self?.pcOnline = online; self?.checking = false }
        }
    }

    /// `tailscale status --json` (read-only), when the Tailscale app is installed.
    private static func tailscaleStatus() -> [String: Any]? {
        let cli = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        guard FileManager.default.isExecutableFile(atPath: cli) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["status", "--json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

extension StatusModel {
    /// The open question or next-step box for a session (from its last background read). Only
    /// while it isn't busy: once you answer, a new turn starts and the old one is moot.
    func pending(for s: Session) -> PendingPrompt? {
        guard s.state != "working", s.state != "compacting", let p = details.cached(s.id)?.pending,
              !attention.answered.contains(s.id + p.id) else { return nil }
        return p
    }

    /// What a session's lane should flag, most important first.
    func look(for s: Session, now: Double) -> Attention.Look {
        if fleet.remote.contains(s.id), let why = attention.offlineReason { return .offline(why) }
        if let p = pending(for: s) { return .asks(p) }
        if s.state == "waiting" { return .none }                    // the lane already says it needs you
        if attention.unseen(s) { return .unseen }
        if s.state == "working", now - s.updated > Attention.quietAfter { return .quiet }
        return .none
    }

    /// Any session on screen with something for you (the tray icon shows a dot).
    var wantsALook: Bool {
        let now = Date().timeIntervalSince1970
        return shown.contains { s in
            switch look(for: s, now: now) { case .asks, .unseen: return true; default: return false }
        }
    }

    /// Puts what a session's look means into its scene: the words, and the mascot's pose.
    func apply(_ look: Attention.Look, to sc: inout Scene, session s: Session, now: Double, short: Bool) {
        if look != .none { sc.plan = nil }                         // this says more than the step it's on
        switch look {
        case .none: return
        case .asks(let p):
            sc.mood = .waiting
            sc.sleeping = false
            sc.title = p.kind == .question ? "Claude has a question" : "Claude asks"
            sc.subtitle = p.question
        case .unseen:
            if sc.mood == .idle { sc.sleeping = false }
            sc.title = "Finished"
            let ago = Self.duration(now - s.since)
            sc.subtitle = short ? "Not checked · \(ago)" : "\(ago) ago · not checked yet"
        case .offline(let why):
            sc.mood = .idle
            sc.sleeping = false
            sc.title = why
            sc.subtitle = short ? why : "\(why): this PC session can't report"
        case .quiet:
            let q = Self.duration(now - s.updated)
            sc.subtitle = short ? "Quiet \(q)" : "Quiet for \(q) · may be stuck"
        }
    }
}
