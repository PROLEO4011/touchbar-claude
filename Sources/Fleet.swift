import Cocoa

/// A permission prompt waiting in Claude Code, left by claudebar-permission.sh.
struct PermissionAsk {
    let id: String, sid: String, tool: String, created: Double, summary: String
    var details: [String: Any]? = nil      // AskUserQuestion: the questions and their options

    /// The questions of an AskUserQuestion prompt, if this is one.
    var questions: [(header: String, question: String, options: [String], multi: Bool)] {
        guard tool == "AskUserQuestion", let qs = details?["questions"] as? [[String: Any]] else { return [] }
        return qs.compactMap { q in
            guard let text = q["question"] as? String else { return nil }
            let opts = (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            return (q["header"] as? String ?? "", text, opts, q["multiSelect"] as? Bool ?? false)
        }
    }
}

/// One lane of the multi-session bar.
struct Lane {
    let sid: String
    var remote = false
    let scene: Scene
    let title: String
    let subtitle: String
    var look: Attention.Look = .none
}

/// Everything beyond the basic session state that the hooks leave in ~/.claude/claudebar:
/// running subagents, failed tools and pending permission prompts. It also works out which
/// sessions are still alive (their `claude` process is running), a label for each, and how
/// full each one's context window is.
final class Fleet {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar")
    private(set) var subagents: [String: Int] = [:]
    private(set) var background: [String: Int] = [:]      // commands running in the background
    private(set) var fails: [String: (at: Double, tool: String)] = [:]
    private(set) var asks: [PermissionAsk] = []
    private(set) var labels: [String: String] = [:]
    private(set) var context: [String: Double] = [:]
    private(set) var remote: Set<String> = []          // sessions relayed from another computer
    /// Sessions in a stable left-to-right order: first seen, first lane (used when the app's
    /// layout can't be read).
    private(set) var order: [String] = []
    /// The Claude app's split panes, left to right, matched to sessions (empty: no split view).
    private(set) var panes: [PaneSlot] = []
    /// Whether the app's layout could be read at all.
    private(set) var layoutKnown = false
    /// Sessions on screen in the app (every pane, split or not); nil when the layout is unknown.
    /// Sessions that aren't on screen only show on the bar while they need you.
    private(set) var visible: Set<String>?
    /// When each session's last tool was seen to finish, by this app's clock: the hook's clock
    /// only has whole seconds, too coarse for holding a split-second tool on screen.
    private(set) var toolEnded: [String: (key: String, at: Double)] = [:]
    private var dead: Set<String> = []
    private var lastSlow = 0.0
    private var slowRunning = false
    private let slowQueue = DispatchQueue(label: "com.touchbarclaude.fleet", qos: .utility)
    private let reader = TranscriptReader()               // only used by the slow refresh
    private let fm = FileManager.default

    /// Called from StatusModel.tick (every 0.4 s). Returns the sessions that are still alive.
    func refresh(_ sessions: [StatusModel.Session]) -> [StatusModel.Session] {
        let now = Date().timeIntervalSince1970
        if now - lastSlow > 2, !slowRunning {
            // The slow refresh reads files and the process table (about 10 ms): off the main
            // thread, so it never costs the bar a frame mid-swipe. The very first one runs
            // here, so the lanes match the app's split from the start.
            let first = lastSlow == 0
            lastSlow = now
            if first { apply(slowRefresh(sessions, order: order)) } else {
                slowRunning = true
                let order = order
                slowQueue.async { [weak self] in
                    guard let self else { return }
                    let r = self.slowRefresh(sessions, order: order)
                    DispatchQueue.main.async { self.apply(r); self.slowRunning = false }
                }
            }
        }
        readSubagents(now)
        readFails(now)
        readAsks(now)
        let alive = sessions.filter { !dead.contains($0.id) }
        for s in alive where s.tool.isEmpty && !s.recent.isEmpty {
            let key = "\(s.recent) \(s.streak) \(s.updated)"
            if toolEnded[s.id]?.key != key { toolEnded[s.id] = (key, now) }
        }
        toolEnded = toolEnded.filter { id, _ in alive.contains { $0.id == id } }
        order = order.filter { id in alive.contains { $0.id == id } }
        for s in alive.sorted(by: { $0.since < $1.since }) where !order.contains(s.id) { order.append(s.id) }
        return alive
    }

    func label(_ sid: String) -> String { labels[sid] ?? "Claude" }

    /// The last folder in a path, macOS or Windows ("C:\\Users\\me\\app" -> "app").
    static func folderName(_ cwd: String) -> String {
        let name = cwd.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        return name.isEmpty || name.hasPrefix("scratch-") ? "No folder" : name
    }

    // MARK: Liveness, labels, context (every 2 s)

    private struct Slow {
        var labels: [String: String], context: [String: Double], dead: Set<String>, remote: Set<String>
        var layoutKnown: Bool, visible: Set<String>?, panes: [PaneSlot]
    }

    private func apply(_ r: Slow) {
        labels = r.labels; context = r.context; dead = r.dead; remote = r.remote
        layoutKnown = r.layoutKnown; visible = r.visible; panes = r.panes
    }

    /// Runs on `slowQueue` (except the first time): touches no state of its own, only files.
    private func slowRefresh(_ sessions: [StatusModel.Session], order: [String]) -> Slow {
        var newLabels: [String: String] = [:], newContext: [String: Double] = [:]
        var newDead: Set<String> = []
        var newRemote: Set<String> = []
        for s in sessions {
            let meta = Self.root.appendingPathComponent("meta/\(s.id)")
            guard let text = try? String(contentsOf: meta, encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: "\n")
            // Line 4 lists the hook's ancestors; the first is the session's own `claude` process.
            if lines.count > 3, let pid = lines[3].split(separator: " ").first.flatMap({ pid_t($0) }),
               !Self.isClaude(pid) {
                newDead.insert(s.id)
                try? fm.removeItem(at: Self.root.appendingPathComponent("sessions/\(s.id)"))
                try? fm.removeItem(at: meta)
                for d in ["subagents", "background"] { try? fm.removeItem(at: Self.root.appendingPathComponent("\(d)/\(s.id)")) }
                continue
            }
            let cwd = lines.count > 1 ? lines[1] : ""
            newLabels[s.id] = Self.folderName(cwd)
            if lines[0] == "remote" {
                newRemote.insert(s.id)
                // A PC that went to sleep never says goodbye: let idle remote sessions go after 3 h.
                if s.state != "working" && Date().timeIntervalSince1970 - s.updated > 3 * 3600 {
                    newDead.insert(s.id)
                    try? fm.removeItem(at: Self.root.appendingPathComponent("sessions/\(s.id)"))
                    try? fm.removeItem(at: meta)
                    continue
                }
                let d = RemoteServer.details(sid: s.id, cwd: cwd)
                if d.contextTokens > 0 { newContext[s.id] = Double(d.contextTokens) / Double(d.contextLimit) }
            } else if let d = reader.details(transcript: lines[0], cwd: cwd), d.contextTokens > 0 {
                newContext[s.id] = Double(d.contextTokens) / Double(d.contextLimit)
            }
        }
        // The app's own names win: the title it shows for each session (local file or PC report).
        let info = AppLayout.remoteInfo()
        for (sid, i) in info where !i.title.isEmpty && newLabels[sid] != nil { newLabels[sid] = i.title }
        var slots: [PaneSlot] = []
        let refs = AppLayout.paneRefs()
        for ref in refs ?? [] {
            if ref.hasPrefix("draft:") {
                slots.append(PaneSlot(ref: ref, sid: nil, title: "New session", remote: false))
            } else if ref.hasPrefix("local_") {
                let l = AppLayout.localSession(ref)
                let sid = l.map(\.cli).flatMap { c in sessions.contains { $0.id == c } ? c : nil }
                if let sid, let t = l?.title, !t.isEmpty { newLabels[sid] = t }
                slots.append(PaneSlot(ref: ref, sid: sid, title: l?.title ?? "", remote: false))
            } else {
                let sid = info.first { $0.value.bridges.contains(ref) }?.key
                slots.append(PaneSlot(ref: ref, sid: sid.flatMap { s in sessions.contains { $0.id == s } ? s : nil },
                                      title: sid.flatMap { info[$0]?.title } ?? "", remote: true))
            }
        }
        // Same name twice: number them so the lanes can be told apart.
        let counts = Dictionary(grouping: order.filter { newLabels[$0] != nil }, by: { newLabels[$0]! })
        for (name, ids) in counts where ids.count > 1 {
            for (i, id) in ids.enumerated() { newLabels[id] = "\(name) \(i + 1)" }
        }
        return Slow(labels: newLabels, context: newContext, dead: newDead, remote: newRemote,
                    layoutKnown: refs != nil, visible: refs == nil ? nil : Set(slots.compactMap(\.sid)),
                    panes: slots.count >= 2 ? slots : [])
    }

    /// True while `pid` is a running Claude Code process (guards against reused pids).
    private static func isClaude(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }.lowercased()
        return name.contains("claude") || name.contains("node")
    }

    // MARK: Fast state (every tick)

    private func readSubagents(_ now: Double) {
        subagents = countMarkers("subagents", now, maxAge: 45 * 60)      // older: a subagent that never reported back
        // Older: most likely something left running, like a dev server, that Claude isn't waiting on.
        background = countMarkers("background", now, maxAge: 60 * 60)
    }

    /// Marker files per session (see claudebar-hook.sh), dropping any not touched for `maxAge`.
    private func countMarkers(_ name: String, _ now: Double, maxAge: Double) -> [String: Int] {
        let dir = Self.root.appendingPathComponent(name)
        var out: [String: Int] = [:]
        for sid in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !sid.hasPrefix(".") {
            let sub = dir.appendingPathComponent(sid)
            let files = (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            var n = 0
            for f in files {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
                if now - m > maxAge { try? fm.removeItem(at: f) } else { n += 1 }
            }
            if n > 0 { out[sid] = n }
        }
        return out
    }

    private func readFails(_ now: Double) {
        let dir = Self.root.appendingPathComponent("fails")
        var out: [String: (at: Double, tool: String)] = [:]
        for sid in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !sid.hasPrefix(".") {
            guard let s = try? String(contentsOf: dir.appendingPathComponent(sid), encoding: .utf8) else { continue }
            let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
            guard let at = parts.first.flatMap({ Double($0) }) else { continue }
            if now - at < 2 { out[sid] = (at, parts.count > 1 ? parts[1] : "") }
        }
        fails = out
    }

    private func readAsks(_ now: Double) {
        let dir = Self.root.appendingPathComponent("perm")
        var out: [PermissionAsk] = []
        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".req") {
            let id = String(f.dropLast(4))
            guard id.allSatisfy({ $0.isNumber || $0 == "-" }),
                  let s = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
            let l = s.components(separatedBy: "\n")
            guard l.count >= 4, let created = Double(l[2]) else { continue }
            if now - created > 150 { try? fm.removeItem(at: dir.appendingPathComponent(f)); continue }
            var ask = PermissionAsk(id: id, sid: l[0], tool: l[1], created: created, summary: l[3])
            if l.count > 4, !l[4].isEmpty, let d = l[4].data(using: .utf8) {
                ask.details = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            }
            out.append(ask)
        }
        asks = out.sorted { $0.created < $1.created }
    }

    /// Answers a prompt from the Touch Bar; the waiting hook picks the file up within 0.25 s.
    func answer(_ ask: PermissionAsk, allow: Bool) { reply(ask, allow ? "allow" : "deny") }

    /// Answers a question: the original input plus the chosen answers, keyed by question text
    /// (how Claude Code's own question dialog fills them in).
    func answer(_ ask: PermissionAsk, answers: [String: String]) {
        var input = ask.details ?? [:]
        input["answers"] = answers
        guard let d = try? JSONSerialization.data(withJSONObject: input), let s = String(data: d, encoding: .utf8) else { return }
        reply(ask, "answer " + s)
    }

    private func reply(_ ask: PermissionAsk, _ text: String) {
        let dir = Self.root.appendingPathComponent("perm")
        let tmp = dir.appendingPathComponent("\(ask.id).tmp"), res = dir.appendingPathComponent("\(ask.id).res")
        guard (try? text.write(to: tmp, atomically: false, encoding: .utf8)) != nil else { return }
        _ = try? fm.replaceItemAt(res, withItemAt: tmp)
        if !fm.fileExists(atPath: res.path) { try? fm.moveItem(at: tmp, to: res) }
        asks.removeAll { $0.id == ask.id }
    }

    // MARK: Settings shared with the hooks

    static var approveEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "approveOnBar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "approveOnBar"); syncApproveFlag() }
    }

    /// The permission hook only waits for the bar while this file exists.
    static func syncApproveFlag() {
        let flag = root.appendingPathComponent("approve-enabled")
        if approveEnabled {
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: flag.path, contents: Data())
        } else {
            try? FileManager.default.removeItem(at: flag)
        }
    }
}

// MARK: - Scenes per session

extension StatusModel {
    func mood(of s: Session, now: Double) -> Mood {
        switch s.state {
        case "waiting": return .waiting
        case "working": return now - s.updated < Self.staleWorking ? .working : .idle
        case "compacting": return now - s.updated < Self.staleCompacting ? .working : .idle
        case "done": return now - s.since < Self.doneHold ? .done : .idle
        default: return .idle
        }
    }

    /// Adds the extras (tool, tiredness, buddies, finish style...) for the session the scene is about.
    func decorate(_ sc: inout Scene, for s: Session?, now: Double, short: Bool = false) {
        var failedTool = ""
        if let s {
            sc.tool = ToolKind.of(s.tool)
            // A tool that just finished stays up for a moment (a read or an edit takes a split
            // second, too quick to see), and a run of the same tool (edit, edit, edit...) keeps
            // showing while Claude writes the next one, instead of flicking back to thinking.
            let justEnded = fleet.toolEnded[s.id].map { now - $0.at < Self.toolLinger } ?? false
            if s.tool.isEmpty, !s.recent.isEmpty, sc.mood == .working,
               justEnded || (s.streak >= 2 && now - s.updated < 20) {
                sc.tool = ToolKind.of(s.recent)
                let thinking = short ? Self.shortLabel(for: "") : Self.label(for: "")
                if sc.subtitle.hasPrefix(thinking) {
                    sc.subtitle = (short ? Self.shortLabel(for: s.recent) : Self.label(for: s.recent)) + sc.subtitle.dropFirst(thinking.count)
                }
            }
            sc.compacting = s.state == "compacting"
            sc.tired = fleet.context[s.id] ?? 0
            sc.buddies = fleet.subagents[s.id] ?? 0
            if let f = fleet.fails[s.id], sc.mood == .working { sc.failAge = now - f.at; failedTool = f.tool }
            if sc.mood == .done {
                let took = s.since - s.workStart
                sc.celebration = took >= 300 ? .big : [.classic, .fireworks, .dance][Int(s.since) % 3]
            }
        }
        // Its turn is over, but Claude started subagents or background commands and comes back
        // when they finish: say it's waiting on them (its subagents keep busy beside it), not ready.
        if sc.mood == .idle, let s, s.state == "background",
           let on = Self.waitingOn(agents: sc.buddies, tasks: fleet.background[s.id] ?? 0, short: short) {
            sc.title = "Waiting..."
            sc.subtitle = on + " · " + Self.duration(now - s.since)
        } else if sc.mood == .idle {
            let last = s?.updated ?? (shown.map(\.updated).max() ?? launchedAt)
            if Renderer.shouldSleep(idleFor: now - last) {
                sc.sleeping = true
                sc.title = "Zzz..."
                sc.subtitle = "Napping · idle \(Self.duration(now - last))"
            }
        }
        // Waiting on a question (that isn't on the bar): say so, rather than a vague "needs you".
        if sc.mood == .waiting, let s, s.tool == "AskUserQuestion" {
            sc.subtitle = short ? "Has a question" : "Claude has a question for you"
        }
        // The words say what the mascot is showing.
        if sc.compacting { sc.title = "Compacting..."; sc.subtitle = short ? "Compacting" : "Squeezing the context down" }
        if sc.failAge != nil {
            sc.title = "Ouch!"
            sc.subtitle = short ? "\(Self.shortLabel(for: failedTool)) failed" : "\(Self.label(for: failedTool)) failed"
        }
        if sc.buddies > 0 && sc.mood == .working && !sc.compacting {
            // Between its own tools, the main session is waiting on its subagents: show it conducting.
            if sc.tool == .think, sc.failAge == nil, let s, s.tool.isEmpty {
                sc.tool = .agent
                sc.subtitle = short ? "Subagents" : "Waiting on subagents"
            }
            sc.subtitle += " · \(sc.buddies) agent\(sc.buddies == 1 ? "" : "s")"
        }
        if sc.tired >= 0.8 && !sc.sleeping && sc.mood != .done {     // sweating: worth a /compact soon
            sc.subtitle += " · context \(Int((sc.tired * 100).rounded()))%"
        }
        // Working through a task list: which step (a failure or compacting says more for now).
        if let s, sc.mood == .working, !sc.compacting, sc.failAge == nil, let p = details.cached(s.id)?.plan.progress {
            sc.plan = p
            sc.planKey = s.id
        }
    }

    /// "Waiting on 2 subagents and a background task" (lanes: "Waiting · 2 agents, 1 task"), or
    /// nil when nothing is running.
    static func waitingOn(agents: Int, tasks: Int, short: Bool) -> String? {
        guard agents + tasks > 0 else { return nil }
        if short {
            let parts = [agents > 0 ? "\(agents) agent\(agents == 1 ? "" : "s")" : nil,
                         tasks > 0 ? "\(tasks) task\(tasks == 1 ? "" : "s")" : nil]
            return "Waiting · " + parts.compactMap { $0 }.joined(separator: ", ")
        }
        let a = agents == 1 ? "a subagent" : "\(agents) subagents"
        let t = tasks == 1 ? "a background task" : "\(tasks) background tasks"
        return "Waiting on " + (agents == 0 ? t : tasks == 0 ? a : "\(a) and \(t)")
    }

    /// Lane-sized tool names, so the elapsed time still fits.
    static func shortLabel(for tool: String) -> String { ToolKind.describe(tool).short }

    /// The scene for the whole bar (single session, tray icon, menu).
    func scene() -> Scene {
        var sc = baseScene()
        let now = Date().timeIntervalSince1970
        decorate(&sc, for: preview == nil ? focusSession : nil, now: now)
        if preview == nil, let s = focusSession { apply(look(for: s, now: now), to: &sc, session: s, now: now, short: false) }
        if preview != nil, let tweak = previewTweak { tweak(&sc) }
        return sc
    }

    /// The mascot beside the info strip: the session the info is about, in its own state. The
    /// whole bar's mood can come from another session (one busy elsewhere would make an idle
    /// session's mascot look like it's thinking).
    func infoScene() -> Scene {
        if preview == nil, let o = focusOverride, let l = lane(for: o, now: Date().timeIntervalSince1970) { return l.scene }
        return scene()
    }

    /// One lane per pane of the app's split view, in the same order and with the app's titles.
    /// Without a split view (or when the layout can't be read), one lane per live session.
    /// A session that isn't on screen in the app only gets a lane while it needs you.
    func lanes() -> [Lane] {
        let now = Date().timeIntervalSince1970
        var out: [Lane] = []
        if !fleet.panes.isEmpty {
            for p in fleet.panes.prefix(3) {
                if let sid = p.sid, let lane = lane(for: sid, now: now) { out.append(lane); continue }
                // A pane whose session hasn't reported yet, a new one being set up, or a cloud session.
                let draft = p.ref.hasPrefix("draft:")
                let title = p.title.isEmpty ? (p.remote ? "Remote session" : "Session") : p.title
                let sub = draft ? "Not started" : "No status yet"
                let sc = Scene(mood: .idle, t: 0, title: "", subtitle: sub)
                out.append(Lane(sid: "pane:" + p.ref, remote: p.remote, scene: sc, title: title, subtitle: sub))
            }
            let shown = Set(fleet.panes.compactMap(\.sid))
            for s in sessions where !shown.contains(s.id) && s.state == "waiting" && out.count < 3 {
                if let lane = lane(for: s.id, now: now) { out.append(lane) }
            }
            return out
        }
        return fleet.order.prefix(3).compactMap { lane(for: $0, now: now) }
    }

    /// How many lanes the bar would show (the bar splits at two).
    var laneCount: Int {
        if !fleet.panes.isEmpty { return fleet.panes.count }
        return fleet.layoutKnown ? 1 : fleet.order.count
    }

    private func lane(for id: String, now: Double) -> Lane? {
        guard let s = sessions.first(where: { $0.id == id }) else { return nil }
        let m = mood(of: s, now: now)
        var sub: String
        switch m {
        case .waiting: sub = "Needs you"
        case .working: sub = "\(Self.shortLabel(for: s.tool)) · \(Self.duration(now - s.workStart))"
        case .done: sub = s.since > s.workStart && s.workStart > 0 ? "Done in \(Self.duration(s.since - s.workStart))" : "Done!"
        case .idle: sub = "Ready"
        }
        var sc = Scene(mood: m, t: max(0, now - s.since), title: "", subtitle: sub)
        decorate(&sc, for: s, now: now, short: true)
        let look = look(for: s, now: now)
        apply(look, to: &sc, session: s, now: now, short: true)
        return Lane(sid: id, remote: fleet.remote.contains(id), scene: sc, title: fleet.label(id),
                    subtitle: sc.plan?.laneLine(sc.subtitle) ?? sc.subtitle, look: look)
    }

    var hiddenLaneCount: Int { fleet.panes.isEmpty ? max(0, fleet.order.count - 3) : max(0, fleet.panes.count - 3) }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
