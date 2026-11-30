import Cocoa

// MARK: - Today's stats, from the lines the hook appends to stats/<YYYY-MM-DD>.tsv

struct DayStats {
    var prompts = 0, tools = 0, fails = 0, tasks = 0, sessions = 0
    var worked = 0.0, longest = 0.0

    /// Running totals for today's file and how far into it they go: each look reads only the
    /// lines added since (the file grows all day, and the info strip asks every couple of seconds).
    private static var running = (file: "", offset: UInt64(0), stats: DayStats(), tail: Data())
    private static var cache: (at: Double, stats: DayStats)?
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func today() -> DayStats {
        let now = Date().timeIntervalSince1970
        if let c = cache, now - c.at < 2 { return c.stats }
        let path = Fleet.root.appendingPathComponent("stats/\(day.string(from: Date())).tsv").path
        var r = running
        if r.file != path { r = (path, 0, DayStats(), Data()) }             // a new day
        if let fh = FileHandle(forReadingAtPath: path) {
            let size = (try? fh.seekToEnd()) ?? 0
            if size < r.offset { r = (path, 0, DayStats(), Data()) }       // file was rewritten
            if size > r.offset {
                try? fh.seek(toOffset: r.offset)
                var lines = (r.tail + fh.readDataToEndOfFile()).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
                r.offset = size
                r.tail = Data(lines.removeLast())                          // a half-written last line waits
                for line in lines where !line.isEmpty { r.stats.add(String(decoding: line, as: UTF8.self)) }
            }
            try? fh.close()
        }
        running = r
        cache = (now, r.stats)
        return r.stats
    }

    private mutating func add(_ line: String) {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return }
        switch parts[1] {
        case "prompt": prompts += 1
        case "tool": tools += 1
        case "fail": fails += 1; tools += 1
        case "session": sessions += 1
        case "done":
            tasks += 1
            let d = parts.count > 3 ? Double(parts[3]) ?? 0 : 0
            worked += d
            longest = max(longest, d)
        default: break
        }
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
