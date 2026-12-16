import Cocoa

/// Claude's task list for the turn, rebuilt from its own updates: the Claude app's task list
/// (update_plan, which sends the whole list and then small changes like "advance"), Claude Code's
/// TodoWrite (the whole list each time) and its task tools (TaskCreate / TaskUpdate). The bar
/// shows the step it's on while the session works ("3/7 · Run the tests").
struct TaskPlan: Equatable {
    enum Status: String { case pending, active, done }
    struct Step: Equatable { var text: String; var status: Status; var id = "" }
    var steps: [Step] = []

    static let tools: Set<String> = ["mcp__ccd_turn__update_plan", "mcp__ccd_turn__wrap_up", "TodoWrite", "TaskCreate", "TaskUpdate"]

    /// Where the list stands, while some of it is still to do.
    var progress: PlanProgress? {
        let finished = steps.filter { $0.status == .done }.count
        guard finished < steps.count,
              let i = steps.firstIndex(where: { $0.status == .active }) ?? steps.firstIndex(where: { $0.status != .done }) else { return nil }
        let next = steps[(i + 1)...].first { $0.status != .done }?.text
        return PlanProgress(step: steps[i].text, number: i + 1, total: steps.count, finished: finished, next: next)
    }

    /// Applies one of Claude's task-list tool calls (anything else is left alone).
    mutating func apply(tool: String, input: [String: Any]) {
        switch tool {
        case "mcp__ccd_turn__update_plan":
            if let items = input["items"] as? [[String: Any]] {
                steps = items.compactMap { Self.step($0["content"], $0["status"]) }
            }
            if input["advance"] as? Bool == true {
                let at = steps.firstIndex { $0.status == .active }
                if let at { steps[at].status = .done }
                if let next = steps.indices.first(where: { $0 > (at ?? -1) && steps[$0].status == .pending })
                    ?? steps.firstIndex(where: { $0.status == .pending }) { steps[next].status = .active }
            }
            for n in Self.numbers(input["done"]) where steps.indices.contains(n - 1) { steps[n - 1].status = .done }
            if let n = Self.numbers(input["start"]).first, steps.indices.contains(n - 1) {
                for i in steps.indices where steps[i].status == .active { steps[i].status = .pending }   // one step at a time
                steps[n - 1].status = .active
            }
        case "mcp__ccd_turn__wrap_up":                     // the turn's wrap-up checks the list off
            for i in steps.indices { steps[i].status = .done }
        case "TodoWrite":
            if let todos = input["todos"] as? [[String: Any]] {
                steps = todos.compactMap { Self.step($0["content"], $0["status"]) }
            }
        case "TaskCreate":
            // Task ids count up from 1 in the order they're made (the id itself is only in the result).
            if let s = Self.step(input["subject"], "pending") {
                steps.append(Step(text: s.text, status: .pending, id: String(steps.count + 1)))
            }
        case "TaskUpdate":
            let id = (input["taskId"] as? String) ?? (input["taskId"] as? NSNumber)?.stringValue ?? ""
            guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
            if input["status"] as? String == "deleted" { steps.remove(at: i); return }
            if let st = Self.status(input["status"]) { steps[i].status = st }
            if let s = Self.step(input["subject"], "pending") { steps[i].text = s.text }
        default:
            break
        }
    }

    private static func step(_ text: Any?, _ status: Any?) -> Step? {
        guard let t = text as? String else { return nil }
        let line = String(t.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).prefix(200))
        return line.isEmpty ? nil : Step(text: line, status: Self.status(status) ?? .pending)
    }

    private static func status(_ v: Any?) -> Status? {
        switch v as? String {
        case "in_progress": return .active
        case "completed": return .done
        case "pending": return .pending
        default: return nil
        }
    }

    /// 1-based step numbers, sent as a number, a list of numbers, or either as text.
    private static func numbers(_ v: Any?) -> [Int] {
        if let n = v as? NSNumber { return [n.intValue] }
        if let a = v as? [Any] { return a.flatMap { numbers($0) } }
        if let s = v as? String {
            if let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) { return numbers(o) }
        }
        return []
    }

    // MARK: Kept on disk for PC sessions (their transcripts stay on the PC)

    static func load(_ url: URL) -> TaskPlan? {
        guard let d = try? Data(contentsOf: url),
              let a = (try? JSONSerialization.jsonObject(with: d)) as? [[String: String]] else { return nil }
        return TaskPlan(steps: a.compactMap { o in
            guard let t = o["text"], let st = Status(rawValue: o["status"] ?? "") else { return nil }
            return Step(text: t, status: st, id: o["id"] ?? "")
        })
    }

    func save(_ url: URL) {
        let a = steps.map { ["text": $0.text, "status": $0.status.rawValue, "id": $0.id] }
        guard let d = try? JSONSerialization.data(withJSONObject: a) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}

/// PC sessions' task lists (their transcripts stay on the PC): rebuilt from the task-list tool
/// calls the PC reports (each tool event carries the call's input) and kept in remote/plan for
/// the bar. A new prompt starts a new list. Used on RemoteServer's queue only.
final class RemotePlans {
    private var plans: [String: TaskPlan] = [:]

    static func file(_ sid: String) -> URL { RemoteServer.dir.appendingPathComponent("plan/\(sid).json") }

    func track(_ e: String, _ sid: String, _ j: [String: Any]) {
        let url = Self.file(sid)
        switch e {
        case "prompt", "end":
            // A background task's completion notice comes in as a prompt, but carries on the same task.
            if (j["prompt"] as? String)?.contains("<task-notification>") == true { return }
            plans[sid] = nil
            try? FileManager.default.removeItem(at: url)
        case "tool":
            guard j["agent_id"] == nil, let tool = j["tool_name"] as? String, TaskPlan.tools.contains(tool) else { return }
            var p = plans[sid] ?? TaskPlan.load(url) ?? TaskPlan()
            p.apply(tool: tool, input: j["tool_input"] as? [String: Any] ?? [:])
            plans[sid] = p
            p.save(url)
        default:
            break
        }
    }
}

/// The step a session is on, for the bar.
struct PlanProgress: Equatable {
    var step: String
    var number: Int          // which step (1-based)
    var total: Int
    var finished: Int        // steps done
    var next: String?

    var fraction: Double { total > 0 ? Double(finished) / Double(total) : 0 }

    /// A lane's subtitle with the step after what Claude is doing: "Searching · 2m · 3/7 Run the
    /// tests". What it's doing always shows; the step gets whatever room is left, and is left out
    /// when that's too little to read.
    func laneParts(_ subtitle: String) -> (head: String, step: String) {
        // Minutes are enough next to a step ("7m 36s" -> "7m"): the room goes to the step.
        let doing = subtitle.replacingOccurrences(of: #"(\d+m) \d+s"#, with: "$1", options: .regularExpression)
        return ("\(doing) · \(number)/\(total) ", step)
    }

    func laneLine(_ subtitle: String) -> String {
        let p = laneParts(subtitle)
        return p.head + p.step
    }
}

/// The thin progress line under a lane (or the whole bar's text). Its fill glides to a new
/// length when a step is done, unless Reduce Motion is on.
enum PlanBar {
    private static var shown: [String: (value: Double, at: Double)] = [:]
    private static let clay = CGColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    static func draw(_ c: CGContext, _ r: CGRect, key: String, fraction: Double) {
        let t = CACurrentMediaTime()
        var v = fraction
        if let old = shown[key], !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            v = old.value + (fraction - old.value) * min(1, max(0, t - old.at) * 6)
            if abs(v - fraction) < 0.002 { v = fraction }
        }
        shown[key] = (v, t)
        if shown.count > 20 { shown = shown.filter { t - $0.value.at < 5 } }
        c.setFillColor(CGColor(gray: 1, alpha: 0.13))
        c.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)); c.fillPath()
        guard v > 0 else { return }
        let fill = CGRect(x: r.minX, y: r.minY, width: max(r.height, r.width * CGFloat(min(1, v))), height: r.height)
        c.setFillColor(clay)
        c.addPath(CGPath(roundedRect: fill, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)); c.fillPath()
    }
}
