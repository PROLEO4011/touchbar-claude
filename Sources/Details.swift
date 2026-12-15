import Cocoa

/// What we know about one Claude Code session, read from its transcript (.jsonl).
struct SessionDetails {
    var model = ""            // e.g. "claude-opus-5-5"
    var windowSize = 0        // known context window (remote status line), else inferred
    var effort = ""           // e.g. "medium"
    var contextTokens = 0     // tokens in the context window on the latest request
    var outputTokens: Int?    // total tokens Claude has written this session (nil: not known)
    var prompts = 0           // messages you sent
    var startedAt: Date?
    var project = ""
    var branch = ""
    var pending: PendingPrompt?   // a question or next-step box waiting for your answer
    var plan = TaskPlan()         // Claude's task list for this turn (see Plan.swift)

    var modelName: String { Self.prettyModel(model) }

    /// What the context is measured against: how much Claude Code keeps before it compacts. That's
    /// the whole window, except on 1M-window models, which it compacts at 400k (unless usage has
    /// already gone past that). The window is the status line's when it's known, else by model
    /// (older models have 200k unless marked "[1m]", or usage proves bigger).
    var contextLimit: Int {
        let window = windowSize > 0 ? windowSize
            : (model.contains("[1m]") || contextTokens > 200_000 || Self.hasMillionWindow(model) ? 1_000_000 : 200_000)
        return window >= 1_000_000 && contextTokens <= Self.compactsAt ? Self.compactsAt : window
    }
    static let compactsAt = 400_000

    /// Claude 5 models, Fable, Mythos, and Opus / Sonnet 4.6 and later have a 1M window as standard.
    static func hasMillionWindow(_ id: String) -> Bool {
        let parts = id.replacingOccurrences(of: "[1m]", with: "").split(separator: "-").map(String.init)
        guard parts.count >= 2, parts[0] == "claude", parts[1].allSatisfy(\.isLetter) else { return false }
        let family = parts[1]
        if family == "fable" || family == "mythos" { return true }
        let nums = parts.dropFirst(2).prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.compactMap { Int($0) }
        guard let major = nums.first else { return false }
        let minor = nums.dropFirst().first ?? 0
        return major >= 5 || (major == 4 && minor >= 6 && (family == "opus" || family == "sonnet"))
    }

    static func prettyModel(_ id: String) -> String {
        guard !id.isEmpty else { return "—" }
        var s = id.replacingOccurrences(of: "[1m]", with: "")
        if s.hasPrefix("claude-") { s.removeFirst(7) }
        let parts = s.split(separator: "-").map(String.init)
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }
}

/// Something a session is waiting for you to answer: a question Claude asked (AskUserQuestion),
/// or the next-step box it ended its turn with (a summary, a question and buttons). It stays
/// until you answer or send your next message.
struct PendingPrompt: Equatable {
    enum Kind: Equatable { case question, nextStep }
    var kind: Kind
    var id: String                // the tool call's id
    var recap = ""                // next step: what Claude says it did
    var header = ""               // question: its short tag
    var question = ""
    var options: [String] = []    // button labels, in order
    var multi = false             // question: pick any number, then Submit
    var details: [String] = []    // question: each option's description (the app shows it with the option)
    var count = 1                 // question: how many questions it asks
    var index = 0                 // question: which of them this is
    var parts: [PendingPrompt] = []   // question: every one of them, in order

    /// From AskUserQuestion's input (the first question, with the rest in `parts`).
    static func question(id: String, input: [String: Any]) -> PendingPrompt? {
        let qs = (input["questions"] as? [[String: Any]] ?? []).compactMap { q -> PendingPrompt? in
            guard let text = q["question"] as? String else { return nil }
            let opts = q["options"] as? [[String: Any]] ?? []
            return PendingPrompt(kind: .question, id: id, header: q["header"] as? String ?? "", question: text,
                                 options: opts.compactMap { $0["label"] as? String },
                                 multi: q["multiSelect"] as? Bool ?? false,
                                 details: opts.compactMap { $0["label"] == nil ? nil : ($0["description"] as? String ?? "") })
        }
        guard var first = qs.first else { return nil }
        first.count = qs.count
        first.parts = qs
        return first
    }

    /// The `i`th of a question's parts (itself for a next-step box or a single question).
    func step(_ i: Int) -> PendingPrompt {
        guard kind == .question, parts.indices.contains(i), i > 0 else { return self }
        var p = parts[i]
        p.count = count; p.index = i; p.parts = parts
        return p
    }

    /// From the next-step box's input (the app's wrap-up call); nil when it asks nothing.
    static func nextStep(id: String, input: [String: Any]) -> PendingPrompt? {
        guard let ask = input["ask"] as? String, !ask.isEmpty else { return nil }
        var acts = input["actions"] as? [[String: Any]] ?? []
        if acts.isEmpty, let s = input["actions"] as? String, let d = s.data(using: .utf8) {     // sometimes sent as text
            acts = (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
        }
        let labels = acts.compactMap { $0["label"] as? String ?? ($0["action"] as? String).map { $0.capitalized } }
        return PendingPrompt(kind: .nextStep, id: id, recap: input["recap"] as? String ?? "", question: ask, options: labels)
    }
}

/// Reads session details off the main thread, so opening the info strip never stalls the bar
/// (a long transcript takes a few hundred milliseconds to read the first time). The bar shows
/// the latest result and asks for a fresh one once it's a second old.
final class DetailLoader {
    private let queue = DispatchQueue(label: "com.touchbarclaude.details", qos: .userInitiated)
    private let reader = TranscriptReader()                  // only used on `queue`
    private var results: [String: (at: Double, details: SessionDetails?, limits: Limits?)] = [:]
    private var pending: Set<String> = []

    /// The latest details for a session; `loading` until its first read is done.
    func latest(for sid: String) -> (details: SessionDetails?, limits: Limits?, loading: Bool) {
        let r = results[sid]
        if r.map({ CACurrentMediaTime() - $0.at >= 1 }) ?? true { refresh(sid) }
        return (r?.details, r?.limits, r == nil)
    }

    /// The last result for a session, without asking for a fresh one.
    func cached(_ sid: String) -> SessionDetails? { results[sid]?.details }

    /// Keeps the sessions on screen read ahead, so their details are ready when you open them.
    func prefetch(_ sids: [String]) {
        for sid in sids { _ = latest(for: sid) }
        let now = CACurrentMediaTime()
        results = results.filter { now - $0.value.at < 120 }
    }

    private func refresh(_ sid: String) {
        guard !pending.contains(sid) else { return }
        pending.insert(sid)
        let reader = reader
        queue.async { [weak self] in
            let d = Self.read(sid, with: reader)
            let l = Limits.read(sessionId: sid)
            DispatchQueue.main.async {
                self?.results[sid] = (CACurrentMediaTime(), d, l)
                self?.pending.remove(sid)
            }
        }
    }

    private static func read(_ sid: String, with reader: TranscriptReader) -> SessionDetails? {
        let meta = StatusModel.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
        // Lines: transcript (or "remote"), folder, ... The folder can be empty, so keep empty lines.
        guard let lines = try? String(contentsOf: meta, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
              let path = lines.first, !path.isEmpty else { return nil }
        let cwd = lines.count > 1 ? lines[1] : ""
        return path == "remote" ? RemoteServer.details(sid: sid, cwd: cwd) : reader.details(transcript: path, cwd: cwd)
    }
}

/// Reads transcripts incrementally (only the bytes appended since the last read).
final class TranscriptReader {
    private struct Cache {
        var offset: UInt64; var details: SessionDetails; var tail: Data
        var lastMessage = "", lastOutput = 0   // a reply is split over several lines, each with its usage
    }
    private var cache: [String: Cache] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func details(transcript path: String, cwd: String) -> SessionDetails? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var c = cache[path] ?? Cache(offset: 0, details: SessionDetails(), tail: Data())
        let size = (try? fh.seekToEnd()) ?? 0
        if size < c.offset { c = Cache(offset: 0, details: SessionDetails(), tail: Data()) } // file was rewritten
        if size > c.offset {
            try? fh.seek(toOffset: c.offset)
            let chunk = c.tail + (fh.readDataToEndOfFile())
            c.offset = size
            var lines = chunk.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
            c.tail = Data(lines.removeLast())   // keep any half-written last line for next time
            for line in lines where !line.isEmpty { apply(Data(line), to: &c) }
        }
        if !cwd.isEmpty { c.details.project = (cwd as NSString).lastPathComponent }
        cache[path] = c
        return c.details
    }

    private func apply(_ line: Data, to c: inout Cache) {
        var d = c.details
        defer { c.details = d }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        let type = obj["type"] as? String
        if d.startedAt == nil, let ts = obj["timestamp"] as? String { d.startedAt = iso.date(from: ts) }
        if let b = obj["gitBranch"] as? String, !b.isEmpty, b != "HEAD" { d.branch = b }
        if (obj["isSidechain"] as? Bool) == true { return }   // subagent traffic: not the main context
        if type == "user", let msg = obj["message"] as? [String: Any] {
            // Count real prompts, not tool results (those are also "user" messages).
            let arr = msg["content"] as? [[String: Any]] ?? []
            let isPrompt = msg["content"] is String || arr.contains(where: { $0["type"] as? String == "text" })
            if isPrompt { d.prompts += 1 }
            // Your next message answers whatever was open; a question's own answer comes back as its result.
            // A new turn starts its own task list (or none).
            if isPrompt && (obj["isMeta"] as? Bool) != true { d.pending = nil; d.plan = TaskPlan() }
            if let p = d.pending, p.kind == .question,
               arr.contains(where: { $0["type"] as? String == "tool_result" && $0["tool_use_id"] as? String == p.id }) { d.pending = nil }
        }
        guard type == "assistant", let msg = obj["message"] as? [String: Any] else { return }
        for block in msg["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
            let id = block["id"] as? String ?? "", input = block["input"] as? [String: Any] ?? [:]
            let name = block["name"] as? String ?? ""
            if TaskPlan.tools.contains(name) { d.plan.apply(tool: name, input: input) }
            switch name {
            case "AskUserQuestion": d.pending = PendingPrompt.question(id: id, input: input)
            case "mcp__ccd_turn__wrap_up": d.pending = PendingPrompt.nextStep(id: id, input: input)
            default: break
            }
        }
        if let m = msg["model"] as? String, m.hasPrefix("claude") { d.model = m }
        if let e = obj["effort"] as? String { d.effort = e }
        if let u = msg["usage"] as? [String: Any] {
            let n = { (k: String) in (u[k] as? Int) ?? 0 }
            let ctx = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
            if ctx > 0 { d.contextTokens = ctx }
            // Claude Code writes one line per part of a reply (text, each tool call), and every
            // line repeats the reply's usage: count each reply once, by its message id.
            let out = n("output_tokens"), id = msg["id"] as? String ?? ""
            if !id.isEmpty && id == c.lastMessage {
                d.outputTokens = (d.outputTokens ?? 0) + max(0, out - c.lastOutput)
                c.lastOutput = max(out, c.lastOutput)
            } else {
                d.outputTokens = (d.outputTokens ?? 0) + out
                c.lastMessage = id; c.lastOutput = out
            }
        }
    }
}

func compactTokens(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))k" }
    return "\(n)"
}

/// Account-wide plan usage + per-session cost, captured by the Touchbar Claude status line.
struct Limits {
    var fiveHour: Double?, fiveReset: Double?
    var week: Double?, weekReset: Double?
    var cost: Double?

    static func read(sessionId: String?) -> Limits? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/status")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let jsons = files.filter { $0.pathExtension == "json" }
        func load(_ u: URL) -> [String: Any]? {
            guard let d = try? Data(contentsOf: u) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        func mtime(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        var l = Limits()
        // Plan limits are per account, so the newest file wins.
        if let newest = jsons.max(by: { mtime($0) < mtime($1) }), let o = load(newest),
           let rl = o["rate_limits"] as? [String: Any] {
            let five = rl["five_hour"] as? [String: Any], week = rl["seven_day"] as? [String: Any]
            l.fiveHour = (five?["used_percentage"] as? NSNumber)?.doubleValue
            l.fiveReset = (five?["resets_at"] as? NSNumber)?.doubleValue
            l.week = (week?["used_percentage"] as? NSNumber)?.doubleValue
            l.weekReset = (week?["resets_at"] as? NSNumber)?.doubleValue
        }
        if let sid = sessionId, let o = load(dir.appendingPathComponent("\(sid).json")),
           let cost = o["cost"] as? [String: Any] {
            l.cost = (cost["total_cost_usd"] as? NSNumber)?.doubleValue
        }
        return l
    }
}
