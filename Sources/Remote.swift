import Cocoa
import Network
import Security

/// Sessions on another computer (your Windows PC running Remote Control) report here over
/// Tailscale. Its Claude Code hooks POST each event with curl.exe; this feeds them through the
/// same hook script local sessions use, so remote sessions get lanes, tools, stats, sounds and
/// Allow / Deny like local ones.
///
/// Safety: only connections from your tailnet (100.64.0.0/10, fd7a:115c:a1e0::/48) or this Mac
/// are accepted, every request needs the secret key, and Tailscale encrypts the link.
final class RemoteServer {
    static let port: UInt16 = 47821
    static let shared = RemoteServer()
    static var dir: URL { Fleet.root.appendingPathComponent("remote") }
    static var isConfigured: Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("token").path) }

    private let queue = DispatchQueue(label: "touchbarclaude.remote")
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    private struct Ask { let id: String; let sid: String; let conn: NWConnection; let created: Double; let req: String; var shown: Bool }
    private var asks: [String: Ask] = [:]
    private var lastDone: [String: Double] = [:]
    private var edges: [String: Double] = [:]     // when each session's turn last began or ended (this Mac's clock)
    private var counter = 0
    private var pairing: (code: String, until: Double)?
    private(set) var lastHeard: Double = 0
    private let relay = AnswerRelay()
    private let plans = RemotePlans()             // only used on `queue`

    // MARK: Lifecycle

    func start() {
        queue.async { [self] in
            guard listener == nil, let port = NWEndpoint.Port(rawValue: Self.port) else { return }
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let l = try? NWListener(using: params, on: port) else { NSLog("Touchbar Claude: can't listen on \(Self.port)"); return }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            relay.note = { [weak self] what, sid in
                self?.logEvent(Date().timeIntervalSince1970, what, sid, [:])
                if what == "wait-new" { self?.settle(sid) }
            }
            l.start(queue: queue)
            listener = l
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in
                self?.checkAsks()
                self?.relay.tick(now: Date().timeIntervalSince1970)
            }
            t.resume()
            timer = t
        }
    }

    /// Opens a 15-minute window in which the PC can fetch its setup script once.
    func openPairing() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let code = String(bytes.map { alphabet[Int($0) % alphabet.count] })
        _ = Self.token                                   // make sure a key exists
        queue.sync { pairing = (code, Date().timeIntervalSince1970 + 15 * 60) }
        start()
        return code
    }

    /// Forget the PC: its hooks start getting "401" and the bar ignores them.
    func disconnect() {
        try? FileManager.default.removeItem(at: Self.dir.appendingPathComponent("token"))
        Self.cachedToken = nil
    }

    // MARK: Key

    private static var cachedToken: String?
    static var token: String {
        if let t = cachedToken { return t }
        let url = dir.appendingPathComponent("token")
        if let s = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 32 {
            cachedToken = s
            return s
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        FileManager.default.createFile(atPath: url.path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
        cachedToken = t
        return t
    }

    // MARK: Connections & HTTP

    private func accept(_ c: NWConnection) {
        guard Self.allowed(c.endpoint) else { c.cancel(); return }
        if case let .hostPort(host, _) = c.endpoint, case let .ipv4(a) = host, a.rawValue.first != 127 {
            let ip = [UInt8](a.rawValue).map(String.init).joined(separator: ".")
            if ip != Self.pcAddress { try? ip.write(to: Self.dir.appendingPathComponent("peer"), atomically: true, encoding: .utf8) }
        }
        c.start(queue: queue)
        read(c, Data())
    }

    private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var b = buffer
            if let data { b.append(data) }
            if b.count > 8_000_000 { self.respond(c, 413); return }
            if let req = Request(b) { self.route(req, c); return }
            if done || error != nil { c.cancel(); return }
            self.read(c, b)
        }
    }

    private struct Request {
        let method: String, path: String, headers: [String: String], body: Data
        init?(_ d: Data) {
            guard let end = d.range(of: Data("\r\n\r\n".utf8)),
                  let head = String(data: d[..<end.lowerBound], encoding: .utf8) else { return nil }
            let lines = head.components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            guard first.count >= 2 else { return nil }
            var h: [String: String] = [:]
            for l in lines.dropFirst() {
                guard let i = l.firstIndex(of: ":") else { continue }
                h[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(h["content-length"] ?? "0") ?? 0
            let body = d[end.upperBound...]
            guard body.count >= length else { return nil }
            method = String(first[0]); path = String(first[1].split(separator: "?").first ?? ""); headers = h
            self.body = Data(body.prefix(length))
        }
    }

    private func respond(_ c: NWConnection, _ status: Int, _ body: String = "", type: String = "text/plain; charset=utf-8",
                         sent: ((Bool) -> Void)? = nil) {
        let reasons = [200: "OK", 204: "No Content", 401: "Unauthorized", 404: "Not Found", 410: "Gone", 413: "Too Large"]
        let b = Data(body.utf8)
        var head = "HTTP/1.1 \(status) \(reasons[status] ?? "OK")\r\nConnection: close\r\nContent-Length: \(b.count)\r\n"
        if !b.isEmpty { head += "Content-Type: \(type)\r\n" }
        c.send(content: Data((head + "\r\n").utf8) + b, completion: .contentProcessed { error in
            sent?(error == nil && c.state == .ready)
            c.cancel()
        })
    }

    private func route(_ r: Request, _ c: NWConnection) {
        let parts = r.path.split(separator: "/").map(String.init)
        if r.method == "GET", parts.count == 2, parts[0] == "pair" { servePairing(parts[1], c); return }
        guard Self.same(r.headers["x-tbc-key"] ?? "", Self.isConfigured ? Self.token : UUID().uuidString) else { respond(c, 401); return }
        lastHeard = Date().timeIntervalSince1970
        switch (r.method, parts.first ?? "") {
        case ("GET", "ping"): respond(c, 200, "ok")
        case ("POST", "e") where parts.count == 2: respond(c, event(parts[1], r.body) ? 200 : 204)
        case ("POST", "s"): status(r.body); respond(c, 204)
        case ("POST", "m"): info(r.body); respond(c, 204)
        case ("POST", "ask"): ask(r.body, c)
        case ("GET", "wait") where parts.count == 3:
            relay.wait(sid: Self.clean(parts[1]), id: Self.clean(parts[2]), now: lastHeard) { [weak self] status, body, sent in
                self?.respond(c, status, body, sent: sent)
            }
        default: respond(c, 404)
        }
    }

    /// An answer you tapped on the bar for a PC session's next-step box, for its waiting hook.
    /// `done` (on the main thread) says whether the hook took it; if not, answer in the app.
    func answerPC(sid: String, text: String, done: @escaping (Bool) -> Void) {
        let line = String(text.components(separatedBy: .newlines).joined(separator: " ").prefix(500))
        queue.async { [self] in
            relay.answer(sid: sid, text: line, now: Date().timeIntervalSince1970) { ok in DispatchQueue.main.async { done(ok) } }
        }
    }

    // MARK: Events

    private static let events: Set<String> = ["idle", "prompt", "working", "tool", "fail", "waiting", "done",
                                              "compact", "compacted", "sub-start", "sub-stop", "end"]

    /// True only for a turn's end sent again that the bar had missed (see catchUp).
    private func event(_ e: String, _ body: Data) -> Bool {
        guard Self.events.contains(e), let j = Self.json(body), let sid = Self.sid(j) else { return false }
        if e == "done", let at = (j["catchup_at"] as? NSNumber)?.doubleValue { return catchUp(sid, at, j) }
        let now = Date().timeIntervalSince1970
        logEvent(now, e, sid, j)
        plans.track(e, sid, j)
        // Tool updates are sent in the background on the PC, so one can land just after "done".
        if (e == "tool" || e == "working"), let d = lastDone[sid], now - d < 2 { return false }
        if e == "done" { lastDone[sid] = now }
        if e == "prompt" { lastDone[sid] = nil }
        if ["prompt", "done", "idle", "end"].contains(e) { edges[sid] = now }
        relay.moved(sid: sid, event: e, now: now)
        if ["tool", "fail", "prompt", "done", "end", "idle", "compact"].contains(e) {
            closeAsks(for: sid)
            try? FileManager.default.removeItem(at: Self.questionFile(sid))   // answered, or the session moved on
        }
        // Claude Code's notice that a prompt has waited ~6 s for you: one the PC's app didn't approve.
        if e == "waiting" { for (id, a) in asks where a.sid == sid { show(id) } }
        Self.runHook(e, j)
        return false
    }

    /// Diagnostics: the last 400 events from the PC (time, event, session, tool, subagent and
    /// agent markers; never any content) in remote/events.log.
    private func logEvent(_ now: Double, _ e: String, _ sid: String, _ j: [String: Any]) {
        let url = Self.dir.appendingPathComponent("events.log")
        let agent = (j["agent_id"] as? String).map { "agent_id=\($0.prefix(8))" } ?? "-"
        let type = (j["agent_type"] as? String).map { "agent_type=\($0)" } ?? "-"
        let trigger = (j["trigger"] as? String).map { " trigger=\($0)" } ?? ""
        let mode = e == "ask" ? (j["permission_mode"] as? String).map { " mode=\($0)" } ?? "" : ""
        let line = String(format: "%.2f", now) + " \(e) \(sid.prefix(8)) tool=\(j["tool_name"] as? String ?? "-") \(agent) \(type)\(trigger)\(mode)\n"
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").suffix(399).map(String.init)
        lines.append(line.trimmingCharacters(in: .newlines))
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// A turn that ended while this Mac couldn't hear it (asleep, or the app restarting) would
    /// leave its lane stuck on "working". A waiting hook checking in is proof the turn is over
    /// (it only starts once one is), so a lane still "working" with nothing heard for a while is
    /// marked done. (A hook can check in a moment before the PC's own "done" arrives, hence the wait.)
    private func settle(_ sid: String) {
        let f = Fleet.root.appendingPathComponent("sessions/\(sid)")
        let parts = ((try? String(contentsOf: f, encoding: .utf8)) ?? "").split(separator: " ")
        guard parts.count >= 4, parts[0] == "working" || parts[0] == "compacting",
              let updated = Double(parts[3]), Date().timeIntervalSince1970 - updated > 20 else { return }
        logEvent(Date().timeIntervalSince1970, "done", sid, ["trigger": "missed"])
        Self.runHook("done", ["session_id": sid], ended: Int(updated))   // timed to when it was last heard
    }

    /// A turn's end, sent again by the PC's waiting hook a few seconds after it happened (and until
    /// the Mac can be reached). Taken only when it was missed: no turn began or ended around then
    /// or since, nothing newer heard, and the lane isn't already showing that finish (15 s allows
    /// for the two clocks). Then the turn's leftovers are cleared, older hooks go home, and the 200
    /// has the PC send the session's info (title, box, context) again.
    private func catchUp(_ sid: String, _ at: Double, _ j: [String: Any]) -> Bool {
        let f = ((try? String(contentsOf: Fleet.root.appendingPathComponent("sessions/\(sid)"), encoding: .utf8)) ?? "").split(separator: " ")
        let since = f.count >= 4 ? Double(f[1]) ?? 0 : 0, heard = f.count >= 4 ? Double(f[3]) ?? 0 : 0
        if edges[sid] ?? 0 > at - 15 || heard > at + 5 || (f.first == "done" && since >= at - 15) { return false }
        let now = Date().timeIntervalSince1970
        edges[sid] = now
        logEvent(now, "done", sid, ["trigger": "caught-up"])
        relay.turnEnded(sid: sid, at: at)
        plans.track("end", sid, j)
        closeAsks(for: sid)
        try? FileManager.default.removeItem(at: Self.questionFile(sid))
        Self.runHook("done", j, ended: Int(min(at, now)))
        return true
    }

    /// Runs the local hook script with just the fields it reads, flagged as a remote session.
    private static func runHook(_ e: String, _ j: [String: Any], ended: Int? = nil) {
        var slim: [String: Any] = [:]
        for k in ["session_id", "tool_name", "cwd", "agent_id", "source", "trigger"] { if let v = j[k] { slim[k] = v } }
        slim["transcript_path"] = "remote"
        // A shell command, so the hook can tell which program it runs (it keeps only that name).
        if let cmd = (j["tool_input"] as? [String: Any])?["command"] as? String {
            slim["tool_input"] = ["command": String(cmd.prefix(4000))]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: slim) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [Fleet.root.appendingPathComponent("claudebar-hook.sh").path, e]
        var env = ProcessInfo.processInfo.environment
        env["CLAUDEBAR_REMOTE"] = "1"
        if let ended { env["CLAUDEBAR_ENDED"] = String(ended) }
        p.environment = env
        let pipe = Pipe()
        p.standardInput = pipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        pipe.fileHandleForWriting.write(data)
        try? pipe.fileHandleForWriting.close()
        p.waitUntilExit()                                // serial queue: events stay in order
    }

    private func status(_ body: Data) {
        guard let j = Self.json(body), let sid = Self.sid(j) else { return }
        let dir = Fleet.root.appendingPathComponent("status")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? body.write(to: dir.appendingPathComponent("\(sid).json"), options: .atomic)
    }

    /// From claudebar-pc.ps1: the PC app's title and Remote Control ids for a session, plus its
    /// model and context (read from the transcript there).
    private func info(_ body: Data) {
        guard let j = Self.json(body), let sid = Self.sid(j) else { return }
        let dir = Fleet.root.appendingPathComponent("remote/info")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? body.write(to: dir.appendingPathComponent("\(sid).json"), options: .atomic)
    }

    // MARK: Allow / Deny

    /// Holds the PC's request open until you answer on the bar (or the session moves on). The PC's Claude
    /// app is asked too and often approves by itself, so Allow / Deny only shows once the PC says the
    /// prompt is waiting for you (see event). Questions always need you, so they show at once.
    private func ask(_ body: Data, _ c: NWConnection) {
        guard let j = Self.json(body), let sid = Self.sid(j) else { respond(c, 204); return }
        let tool = (j["tool_name"] as? String ?? "").filter { $0.isLetter || $0.isNumber || "_.-".contains($0) }
        let question = tool == "AskUserQuestion"
        logEvent(Date().timeIntervalSince1970, "ask", sid, j)
        if question { Self.runHook("waiting", j) }
        // A question stays on the bar until it's answered, even when the PC can't wait: only the hook times out.
        if question, let input = j["tool_input"] as? [String: Any],
           let d = try? JSONSerialization.data(withJSONObject: ["id": j["tool_use_id"] as? String ?? "q", "input": input] as [String: Any]) {
            try? FileManager.default.createDirectory(at: Self.questionFile(sid).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: Self.questionFile(sid))
        }
        // Only hold the PC's prompt for the bar if you're at this Mac; otherwise let it through at once
        // so answering on your phone or the PC is never delayed (the lane still says "Needs you").
        guard Fleet.approveEnabled, Self.secondsIdle() < 120 else { respond(c, 204); return }
        counter += 1
        let now = Date().timeIntervalSince1970
        let id = "\(Int(now))-\(70000 + counter % 10000)"
        let input = j["tool_input"] as? [String: Any] ?? [:]
        let first = ["command", "file_path", "notebook_path", "url", "query", "pattern", "description", "prompt"]
            .lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty } ?? ""
        let summary = String(first.components(separatedBy: .newlines).joined(separator: " ").prefix(300))
        let details = question ? (try? JSONSerialization.data(withJSONObject: input)).flatMap { String(data: $0, encoding: .utf8) } ?? "" : ""
        asks[id] = Ask(id: id, sid: sid, conn: c, created: now, req: "\(sid)\n\(tool)\n\(Int(now))\n\(summary)\n\(details)\n", shown: false)
        if question { show(id) }
        c.stateUpdateHandler = { [weak self] state in                 // the PC gave up (or was answered there)
            if case .failed = state { self?.drop(id) } else if case .cancelled = state { self?.drop(id) }
        }
        watchForHangUp(c, id)
    }

    /// Puts a held request on the bar (perm/<id>.req, read by Fleet).
    private func show(_ id: String) {
        guard let a = asks[id], !a.shown else { return }
        asks[id]?.shown = true
        let perm = Fleet.root.appendingPathComponent("perm")
        try? FileManager.default.createDirectory(at: perm, withIntermediateDirectories: true)
        try? a.req.write(to: perm.appendingPathComponent("\(id).req"), atomically: true, encoding: .utf8)
    }

    /// The PC closing its end (its hook timed out or was cancelled) shows up as end-of-stream.
    private func watchForHangUp(_ c: NWConnection, _ id: String) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            guard let self, self.asks[id] != nil else { return }
            if done || error != nil { self.drop(id); c.cancel() } else { self.watchForHangUp(c, id) }
        }
    }

    private func checkAsks() {
        let perm = Fleet.root.appendingPathComponent("perm")
        let now = Date().timeIntervalSince1970
        for (id, a) in asks {
            let res = perm.appendingPathComponent("\(id).res")
            if let s = try? String(contentsOf: res, encoding: .utf8) {
                let reply = s.trimmingCharacters(in: .whitespacesAndNewlines)
                let decision: String
                if reply.hasPrefix("answer ") { decision = #"{"behavior":"allow","updatedInput":"# + reply.dropFirst(7) + "}" }
                else if reply == "allow" { decision = #"{"behavior":"allow"}"# }
                else { decision = #"{"behavior":"deny","message":"Denied from the Touch Bar."}"# }
                finish(id, decision: decision)
                Self.runHook("working", ["session_id": a.sid])
            } else if now - a.created > 120 {
                finish(id, decision: nil)
            }
        }
    }

    private func closeAsks(for sid: String) {
        for (id, a) in asks where a.sid == sid { finish(id, decision: nil) }
    }

    private func finish(_ id: String, decision: String?) {
        guard let a = asks.removeValue(forKey: id) else { return }
        a.conn.stateUpdateHandler = nil
        removeAskFiles(id)
        if let decision {
            respond(a.conn, 200, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":\#(decision)}}"#, type: "application/json")
        } else {
            respond(a.conn, 204)
        }
    }

    private func drop(_ id: String) {
        guard asks.removeValue(forKey: id) != nil else { return }
        removeAskFiles(id)
    }

    private func removeAskFiles(_ id: String) {
        let perm = Fleet.root.appendingPathComponent("perm")
        try? FileManager.default.removeItem(at: perm.appendingPathComponent("\(id).req"))
        try? FileManager.default.removeItem(at: perm.appendingPathComponent("\(id).res"))
    }

    // MARK: Pairing

    private func servePairing(_ code: String, _ c: NWConnection) {
        guard let p = pairing, Self.same(code.uppercased(), p.code), Date().timeIntervalSince1970 < p.until,
              let ip = Self.tailscaleIP() else { respond(c, 404); return }
        pairing = nil                                         // one use only
        respond(c, 200, RemoteSetup.windowsScript(mac: "http://\(ip):\(Self.port)", key: Self.token))
    }

    // MARK: Helpers

    private static func json(_ d: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: d) as? [String: Any] }

    private static func sid(_ j: [String: Any]) -> String? {
        let s = clean(j["session_id"] as? String ?? "")
        return s.isEmpty ? nil : s
    }

    private static func clean(_ s: String) -> String { String(s.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }.prefix(100)) }

    /// Seconds since you last touched this Mac's keyboard, trackpad or Touch Bar.
    private static func secondsIdle() -> Double {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
    }

    /// Compares secrets without leaking how much matched.
    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Only your tailnet and this Mac may connect.
    private static func allowed(_ e: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = e else { return false }
        switch host {
        case .ipv4(let a):
            let b = [UInt8](a.rawValue)
            return b[0] == 127 || (b[0] == 100 && (b[1] & 0xC0) == 64)
        case .ipv6(let a):
            let b = [UInt8](a.rawValue)
            if a == .loopback { return true }
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {     // IPv4-mapped
                return b[12] == 127 || (b[12] == 100 && (b[13] & 0xC0) == 64)
            }
            return b[0] == 0xfd && b[1] == 0x7a && b[2] == 0x11 && b[3] == 0x5c && b[4] == 0xa1 && b[5] == 0xe0
        default:
            return false
        }
    }

    // MARK: What the remote status line told us

    static func questionFile(_ sid: String) -> URL { dir.appendingPathComponent("question/\(sid).json") }

    /// The PC's tailnet address, as last seen on an incoming connection.
    static var pcAddress: String? {
        (try? String(contentsOf: dir.appendingPathComponent("peer"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A question or next-step box a PC session is waiting on: the question it asked (kept by
    /// `ask`), else the box its helper reported at the end of the turn.
    static func pending(sid: String, info: [String: Any]?) -> PendingPrompt? {
        if let d = try? Data(contentsOf: questionFile(sid)), let o = json(d), let input = o["input"] as? [String: Any],
           let q = PendingPrompt.question(id: o["id"] as? String ?? "q", input: input) { return q }
        guard let box = info?["pending"] as? [String: Any] else { return nil }
        return PendingPrompt.nextStep(id: box["id"] as? String ?? "box", input: box)
    }

    /// Model, context and session time for a remote session, from its status-line data.
    static func details(sid: String, cwd: String) -> SessionDetails {
        var d = SessionDetails()
        d.project = Fleet.folderName(cwd)
        let url = Fleet.root.appendingPathComponent("status/\(sid).json")
        let info = (try? Data(contentsOf: Fleet.root.appendingPathComponent("remote/info/\(sid).json"))).flatMap(json)
        d.pending = pending(sid: sid, info: info)
        d.plan = TaskPlan.load(RemotePlans.file(sid)) ?? TaskPlan()
        guard let data = try? Data(contentsOf: url), let o = json(data) else {
            // No status line from the PC: use what its helper read from the transcript.
            if let o = info {
                d.model = o["model"] as? String ?? ""
                d.contextTokens = (o["context_tokens"] as? NSNumber)?.intValue ?? 0
                d.outputTokens = (o["output_tokens"] as? NSNumber)?.intValue     // older helpers don't send it
            }
            return d
        }
        if let m = o["model"] as? [String: Any] { d.model = m["id"] as? String ?? m["display_name"] as? String ?? "" }
        if let e = o["effort"] as? [String: Any] { d.effort = e["level"] as? String ?? "" }
        if let cw = o["context_window"] as? [String: Any] {
            d.windowSize = (cw["context_window_size"] as? NSNumber)?.intValue ?? 0
            if let u = cw["current_usage"] as? [String: Any] {
                let n = { (k: String) in (u[k] as? NSNumber)?.intValue ?? 0 }
                d.contextTokens = n("input_tokens") + n("cache_creation_input_tokens") + n("cache_read_input_tokens")
            } else if let pct = (cw["used_percentage"] as? NSNumber)?.doubleValue, d.windowSize > 0 {
                d.contextTokens = Int(pct / 100 * Double(d.windowSize))
            }
            d.outputTokens = (cw["total_output_tokens"] as? NSNumber)?.intValue
        }
        if let cost = o["cost"] as? [String: Any], let ms = (cost["total_duration_ms"] as? NSNumber)?.doubleValue {
            d.startedAt = Date(timeIntervalSinceNow: -ms / 1000)
        }
        if let wt = o["worktree"] as? [String: Any] { d.branch = wt["branch"] as? String ?? "" }
        return d
    }
}
