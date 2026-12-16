import Foundation

/// Answers you tap on the bar for a PC session's next-step box, handed straight to the PC, so
/// nothing has to be pressed in the Claude app.
///
/// When a PC session's turn ends with a box, its Stop hook (claudebar-wait.ps1, run in the
/// background with Claude Code's `asyncRewake`) keeps asking here whether you've answered; each
/// ask is held open for up to 25 s. Your answer goes back as the reply, and the hook wakes the
/// session with it ("Touch Bar answer: …"; the PC's CLAUDE.md says that's your reply).
///
/// The hook is told to quit (410) once the session moves on without it: you answered in the app
/// or on your phone, the session ended, or a later turn's hook took over.
/// Everything here runs on RemoteServer's queue.
final class AnswerRelay {
    typealias Reply = (_ status: Int, _ body: String, _ sent: @escaping (Bool) -> Void) -> Void

    private struct Waiter { let id: String; let since: Double; var lastSeen: Double; var held: (reply: Reply, until: Double)? }
    private struct Answer { let text: String; let until: Double; let done: (Bool) -> Void }
    private var waiters: [String: Waiter] = [:]          // by session
    private var answers: [String: Answer] = [:]          // by session, until a waiter picks it up
    private var retired: Set<String> = []                // waiters told to quit
    private var staleBefore: [String: Int64] = [:]       // by session: hooks started before this (ms) are from a finished turn

    static let hold = 25.0, pickUp = 4.0
    /// For remote/events.log: what happened ("wait-new", "wait-answer", …) and to which session.
    var note: (String, String) -> Void = { _, _ in }

    /// GET /wait/<session>/<waiter>: the PC's hook asking for your answer.
    func wait(sid: String, id: String, now: Double, reply: @escaping Reply) {
        if retired.contains(id) || Self.started(id) < staleBefore[sid] ?? 0 { return reply(410, "", { _ in }) }
        if let cur = waiters[sid]?.id, cur != id {
            // The hook's name starts with when it started (on the PC): a later turn's hook takes
            // over, and one from an earlier turn (held up while the Mac was away) goes home.
            if Self.started(id) < Self.started(cur) { return reply(410, "", { _ in }) }
            retire(sid)
        }
        if waiters[sid] == nil { note("wait-new", sid) }
        var w = waiters[sid] ?? Waiter(id: id, since: now, lastSeen: now, held: nil)
        w.held?.reply(204, "", { _ in })                      // (only one ask at a time)
        w.lastSeen = now
        w.held = nil
        waiters[sid] = w
        if let a = answers.removeValue(forKey: sid) { return deliver(a, to: sid, reply) }
        waiters[sid]?.held = (reply, now + Self.hold)
    }

    /// From the bar: hands `text` to the session's waiting hook. `done(false)` when there's no
    /// hook waiting (an older PC setup, or the PC is away), so the bar can answer in the app instead.
    func answer(sid: String, text: String, now: Double, done: @escaping (Bool) -> Void) {
        guard let w = waiters[sid], w.held != nil || now - w.lastSeen < Self.hold + 10 else {
            note("wait-none", sid)
            return done(false)
        }
        let a = Answer(text: text, until: now + Self.pickUp, done: done)
        if let held = w.held { deliver(a, to: sid, held.reply) } else { answers[sid] = a }
    }

    /// An event from the PC: a new turn (yours or another), or the session ending, sends the
    /// hook home. Tool updates are sent in the background, so ones from just before the turn
    /// ended can trail in for a moment; those don't count.
    func moved(sid: String, event e: String, now: Double) {
        guard let w = waiters[sid] else { return }
        if ["prompt", "end", "compact"].contains(e) || (["working", "tool", "fail"].contains(e) && now - w.since > 3) {
            retire(sid)
        }
    }

    /// A turn that ended at `at` (PC clock, seconds) was only heard late, so the session moved on
    /// while the Mac was away: hooks from before then go home, now or whenever they ask again.
    func turnEnded(sid: String, at: Double) {
        let cut = Int64(at * 1000)
        staleBefore[sid] = cut
        if let w = waiters[sid], Self.started(w.id) < cut { retire(sid) }
    }

    /// Every quarter second: held asks past their time get "nothing yet", answers nobody picked
    /// up go back to the bar, and hooks that stopped asking are forgotten.
    func tick(now: Double) {
        for (sid, w) in waiters {
            if let h = w.held, now > h.until { h.reply(204, "", { _ in }); waiters[sid]?.held = nil }
            else if w.held == nil, now - w.lastSeen > 90 { waiters[sid] = nil }
        }
        for (sid, a) in answers where now > a.until {
            answers[sid] = nil
            a.done(false)
        }
    }

    private static func started(_ id: String) -> Int64 { Int64(id.split(separator: "-").first ?? "") ?? 0 }

    private func deliver(_ a: Answer, to sid: String, _ reply: Reply) {
        if let w = waiters.removeValue(forKey: sid) { retired.insert(w.id) }   // its job is done
        note("wait-answer", sid)
        reply(200, a.text, a.done)
    }

    private func retire(_ sid: String) {
        guard let w = waiters.removeValue(forKey: sid) else { return }
        note("wait-gone", sid)
        if retired.count > 500 { retired.removeAll() }
        retired.insert(w.id)
        w.held?.reply(410, "", { _ in })
    }
}

extension RemoteServer {
    /// What of a PC event the hook gets: only the fields it uses, never prompts or tool output.
    /// That includes the id of a command or Monitor Claude starts in the background (or stops),
    /// and, for a background task's completion notice, just its task ids and whether it says
    /// the task ended (a Monitor's notices carry events until the last one).
    static func hookInput(_ j: [String: Any]) -> [String: Any] {
        var slim: [String: Any] = [:]
        for k in ["session_id", "tool_name", "cwd", "agent_id", "source", "trigger"] { if let v = j[k] { slim[k] = v } }
        slim["transcript_path"] = "remote"
        let input = j["tool_input"] as? [String: Any] ?? [:]
        var keep: [String: Any] = [:]
        // A shell command, so the hook can tell which program it runs (it keeps only that name).
        if let cmd = input["command"] as? String { keep["command"] = String(cmd.prefix(4000)) }
        for k in ["task_id", "shell_id"] { if let v = input[k] as? String { keep[k] = v } }
        if !keep.isEmpty { slim["tool_input"] = keep }
        if let r = j["tool_response"] as? [String: Any] {
            let ids = ["backgroundTaskId", "taskId"].reduce(into: [String: Any]()) { o, k in if let v = r[k] as? String { o[k] = v } }
            if !ids.isEmpty { slim["tool_response"] = ids }
        }
        if let p = j["prompt"] as? String, p.contains("<task-notification>") {
            slim["prompt"] = p.components(separatedBy: "</task-notification>").compactMap { block -> String? in
                guard let a = block.range(of: "<task-id>"), let b = block.range(of: "</task-id>", range: a.upperBound..<block.endIndex)
                else { return nil }
                let ended = block.contains("<status>") ? "\n<status>ended</status>" : ""
                return "<task-notification>\n<task-id>\(block[a.upperBound..<b.lowerBound])</task-id>\(ended)\n</task-notification>"
            }.joined(separator: "\n")
        }
        return slim
    }
}
