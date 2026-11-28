import Cocoa

// MARK: - Today's stats, from the lines the hook appends to stats/<YYYY-MM-DD>.tsv

struct DayStats {
    var prompts = 0, tools = 0, fails = 0, tasks = 0, sessions = 0
    var worked = 0.0, longest = 0.0

    private static var cache: (at: Double, stats: DayStats)?

    static func today() -> DayStats {
        let now = Date().timeIntervalSince1970
        if let c = cache, now - c.at < 2 { return c.stats }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        let url = Fleet.root.appendingPathComponent("stats/\(f.string(from: Date())).tsv")
        var s = DayStats()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { continue }
            switch parts[1] {
            case "prompt": s.prompts += 1
            case "tool": s.tools += 1
            case "fail": s.fails += 1; s.tools += 1
            case "session": s.sessions += 1
            case "done":
                s.tasks += 1
                let d = parts.count > 3 ? Double(parts[3]) ?? 0 : 0
                s.worked += d
                s.longest = max(s.longest, d)
            default: break
            }
        }
        cache = (now, s)
        return s
    }
}

// MARK: - Sounds when a session needs you or finishes

final class Chimes {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "sounds") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sounds") }
    }
    private var last: [String: String] = [:]
    private var reminded: Set<String> = []
    private static let quickTask = 20.0       // no chime for replies faster than this
    private static let remindAfter = 120.0    // ping once more if a prompt is still waiting

    /// `visible`: sessions on screen in the app; a session off screen only pings when it needs you.
    func update(_ sessions: [StatusModel.Session], visible: Set<String>? = nil) {
        let now = Date().timeIntervalSince1970
        for s in sessions {
            defer { last[s.id] = s.state }
            if s.state != "waiting" { reminded.remove(s.id) }
            guard let prev = last[s.id] else { continue }        // first sighting: stay quiet
            if prev != s.state {
                if s.state == "waiting" { play("Ping") }
                if s.state == "done", prev != "done", s.since - s.workStart >= Self.quickTask, visible?.contains(s.id) ?? true {
                    play(s.since - s.workStart >= 300 ? "Hero" : "Glass")
                }
            } else if s.state == "waiting", now - s.since >= Self.remindAfter, !reminded.contains(s.id) {
                reminded.insert(s.id)
                play("Ping")
            }
        }
        last = last.filter { id, _ in sessions.contains { $0.id == id } }
    }

    func play(_ name: String) {
        guard Self.enabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }
}
