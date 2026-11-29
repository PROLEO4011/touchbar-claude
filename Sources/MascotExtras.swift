import Cocoa

// Extra mascot behaviour layered on the four moods: a prop per kind of tool, sleeping,
// compacting, getting tired as the context fills, flinching when a tool fails, subagent
// buddies, and several ways to celebrate a finished task. Same unit grid as Mascot.swift.

enum ToolKind {
    case build, think, command, read, search, web, agent, tool

    static func of(_ tool: String) -> ToolKind { describe(tool).kind }

    /// One table for every tool: which animation it gets, and how the bar names it
    /// (long for the single view, short for lanes).
    static func describe(_ tool: String) -> (kind: ToolKind, long: String, short: String) {
        // "Bash:grep": a shell command, named by the program it runs (see claudebar-hook.sh).
        if let c = tool.firstIndex(of: ":"), ["Bash", "PowerShell"].contains(tool[..<c]) {
            return shell(String(tool[tool.index(after: c)...]))
        }
        switch tool {
        case "": return (.think, "Thinking", "Thinking")
        case "Bash", "BashOutput", "KillShell", "PowerShell", "Monitor": return (.command, "Running a command", "Command")
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return (.build, "Editing files", "Editing")
        case "Read", "NotebookRead": return (.read, "Reading files", "Reading")
        case "Grep", "Glob", "LS", "LSP": return (.search, "Searching the code", "Searching")
        case "ToolSearch": return (.search, "Looking up tools", "Tools")
        case "WebFetch", "WebSearch": return (.web, "Browsing the web", "Web")
        case "Task", "Agent": return (.agent, "Running a subagent", "Subagent")
        case "SendMessage": return (.agent, "Messaging a subagent", "Subagent")
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "EnterPlanMode", "ExitPlanMode",
             "mcp__ccd_turn__update_plan": return (.think, "Planning", "Planning")
        case "mcp__ccd_turn__wrap_up": return (.think, "Wrapping up", "Wrapping up")
        case "Skill": return (.think, "Using a skill", "Skill")
        case "AskUserQuestion": return (.think, "Asking you something", "Question")
        case "SendUserFile": return (.think, "Sharing a file with you", "Sharing")
        case "PushNotification": return (.think, "Notifying you", "Notifying")
        default:
            if tool.hasPrefix("mcp__claude-in-chrome__") || tool.hasPrefix("mcp__Claude_Browser__") {
                return (.web, "Using the browser", "Browser")
            }
            if tool.hasPrefix("mcp__computer-use__") { return (.tool, "Using your computer", "Computer") }
            if tool.hasPrefix("mcp__") {
                // mcp__<server>__<tool>: name the server ("Using github").
                let server = tool.components(separatedBy: "__").dropFirst().first ?? ""
                let pretty = server.count > 16 || server.contains("-") && server.count > 30 || server.isEmpty ? "a tool" : server
                return (.tool, "Using \(pretty)", "Tool")
            }
            return (.tool, "Using \(tool)", "Tool")
        }
    }

    /// What a shell command is up to, judged by its program (macOS/Linux names and PowerShell's).
    /// Claude does most of its reading and searching through the shell, so this is what makes
    /// those show as reading and searching rather than one long "Running a command".
    private static func shell(_ p: String) -> (kind: ToolKind, long: String, short: String) {
        switch p {
        case "cat", "head", "tail", "less", "more", "bat", "nl", "wc", "sed", "jq", "xxd", "hexdump", "od",
             "strings", "file", "stat", "diff", "cmp", "plutil", "get-content", "gc", "type":
            return (.read, "Reading files", "Reading")
        case "grep", "egrep", "fgrep", "rg", "ag", "ack", "awk", "find", "fd", "ls", "tree", "du", "locate",
             "mdfind", "which", "whereis", "where", "select-string", "sls", "get-childitem", "gci", "dir",
             "get-item", "test-path", "get-command":
            return (.search, "Searching files", "Searching")
        case "curl", "wget", "http", "invoke-webrequest", "iwr", "invoke-restmethod", "irm", "ping", "nslookup",
             "dig", "ssh", "scp", "rsync", "test-netconnection":
            return (.web, "Reaching the network", "Network")
        case "gh": return (.web, "Talking to GitHub", "GitHub")
        case "tee", "cp", "mv", "rm", "rmdir", "mkdir", "touch", "chmod", "chown", "ln", "patch", "unzip", "tar",
             "zip", "ditto", "new-item", "ni", "remove-item", "copy-item", "move-item", "rename-item",
             "set-content", "add-content", "out-file", "expand-archive":
            return (.build, "Changing files", "Files")
        case "make", "cmake", "swiftc", "swift", "xcodebuild", "cargo", "go", "gcc", "g++", "clang", "tsc",
             "msbuild", "dotnet", "gradle", "mvn", "javac", "rustc":
            return (.build, "Building", "Building")
        case "git": return (.command, "Using git", "git")
        case "pytest", "jest", "vitest", "mocha", "rspec", "phpunit": return (.command, "Running tests", "Tests")
        case "npm", "npx", "yarn", "pnpm", "bun", "pip", "pip3", "uv", "brew": return (.command, "Running \(p)", p)
        case "python", "python3", "node", "ruby", "perl", "php", "deno", "osascript", "pwsh", "powershell",
             "bash", "sh", "zsh":
            return (.command, "Running a script", "Script")
        default: return (.command, "Running a command", "Command")
        }
    }
}

enum Celebration { case classic, fireworks, dance, big }

let maxBuddies = 3
let buddyStep: CGFloat = 40        // units between subagent buddies
private let buddyX: CGFloat = 212  // first buddy, just past the mascot's own stage
private let sleepAfter = 10 * 60.0

private func wrap(_ a: Double, _ b: Double) -> Double { let r = a.truncatingRemainder(dividingBy: b); return r < 0 ? r + b : r }

private enum X {
    static let sweat = rgb(0x8EC9F2)
    static let lens = CGColor(srgbRed: 0.62, green: 0.83, blue: 0.96, alpha: 0.55)
    static let ocean = rgb(0x4F86C6)
    static let land = rgb(0x6FBF73)
    static let screen = rgb(0x22272E)
    static let term = rgb(0x7EE787)
    static let alert = rgb(0xE8685C)
}

extension Renderer {
    static func drawScene(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let t = sc.t
        switch sc.mood {
        case .idle:
            if sc.sleeping { drawSleeping(c, t, sc); break }
            var p = idlePose(t)
            if compact { p.gx = 0 }
            finish(c, &p, sc)
        case .waiting:
            var p = waitingPose(t)
            finish(c, &p, sc)
            drawBubble(c, t)
        case .working:
            if let a = sc.failAge { drawFlinch(c, a, sc) }
            else if sc.compacting { drawCompacting(c, t, sc) }
            else { drawWorking(c, sc, compact: compact) }
        case .done:
            drawCelebration(c, sc)
        }
        if !compact && sc.buddies > 0 && sc.mood != .done { drawBuddies(c, t, sc.buddies) }
    }

    /// Tiredness, then the mascot, then sweat on top.
    private static func finish(_ c: CGContext, _ p: inout Pose, _ sc: Scene, prop: ((CGContext) -> Void)? = nil) {
        if sc.tired >= 0.8 && p.eyes == .normal {          // droopy eyelids and a slouch
            p.blink = min(p.blink, 0.5)
            p.eyeDY += 2
            p.bodyDY += 2
        }
        drawMascot(c, p, prop: prop)
        if sc.tired >= 0.6 { drawSweat(c, sc.t, p, heavy: sc.tired >= 0.9) }
    }

    private static func drawSweat(_ c: CGContext, _ t: Double, _ p: Pose, heavy: Bool) {
        let period = heavy ? 0.8 : 1.4
        for (i, x) in (heavy ? [4.0, 96.0] : [4.0]).enumerated() {
            let u = wrap(t + Double(i) * 0.4, period) / period
            let y = CGFloat(2 + 34 * u * u)
            c.setFillColor(X.sweat.copy(alpha: CGFloat(1 - u * 0.7))!)
            let dx = CGFloat(x) + p.gx + p.bodyDX
            c.fill(CGRect(x: dx + 1, y: y + p.gy, width: 3, height: 3))
            c.fill(CGRect(x: dx, y: y + p.gy + 3, width: 5, height: 5))
        }
    }

    // MARK: Working, one look per tool

    private static func drawWorking(_ c: CGContext, _ sc: Scene, compact: Bool) {
        let t = sc.t
        var p = Pose()
        switch sc.tool {
        case .build:
            if !compact { drawWall(c, t) }
            p = workingPose(t)
            finish(c, &p, sc, prop: drawHammer)
            drawSparks(c, t)
        case .think:
            breathe(&p, t); blink(&p, t)
            p.eyeDX = 3; p.eyeDY = -3
            p.rArm.dx = -4; p.rArm.dy = -6 + CGFloat(sin(t * 2.4))   // hand on chin
            p.bodyRot = CGFloat(1.5 * sin(t * 1.3))
            finish(c, &p, sc)
            for i in 0..<3 where wrap(t, 1.6) > Double(i) * 0.4 {
                c.setFillColor(C.paper)
                let s = CGFloat(4 + i * 2)
                c.fill(CGRect(x: 104 + CGFloat(i) * 11, y: 4 - CGFloat(i) * 6 - s, width: s, height: s))
            }
        case .command:
            if !compact { drawTerminal(c, t) }
            let k = Int(t / 0.13)
            p.eyeDY = 4; p.eyeDX = 2
            p.lArm.dy = 12 + (k % 2 == 0 ? 3 : 0)
            p.rArm.dy = 12 + (k % 2 == 1 ? 3 : 0)
            p.bodyDY = k % 4 == 0 ? 0.5 : 0
            finish(c, &p, sc)
            drawLaptop(c)
        case .read:
            breathe(&p, t)
            let u = wrap(t, 1.5) / 1.5
            p.eyeDX = CGFloat(-3 + 7 * u)                   // eyes run along each line
            p.eyeDY = 1
            p.lArm.dy = 10; p.rArm.dy = 10
            finish(c, &p, sc)
            let flip = wrap(t, 3.6) > 3.3 ? CGFloat(-4) : 0  // page turn
            c.setFillColor(C.paper)
            c.fill(CGRect(x: 28, y: 26 + flip, width: 52, height: 36))
            c.setFillColor(C.steelDark)
            var rng = LCG(Int(t / 3.6))
            for i in 0..<4 {
                c.fill(CGRect(x: 33, y: 31 + flip + CGFloat(i) * 7, width: CGFloat(20 + 22 * rng.next()), height: 3))
            }
        case .search:
            let sweep = sin(t * 2 * .pi / 1.6)
            p.rArm.rot = CGFloat(-20 + 22 * sweep)
            p.eyeDX = CGFloat(3 + 2 * sweep)
            blink(&p, t)
            finish(c, &p, sc, prop: drawMagnifier)
        case .web:
            drawGlobe(c, t, compact: compact)
            p.rArm.rot = -35; p.rArm.dx = 4
            p.eyeDX = 4; p.eyeDY = -1
            breathe(&p, t); blink(&p, t)
            finish(c, &p, sc)
        case .agent:
            p.rArm.rot = CGFloat(-20 + 30 * sin(t * 2 * .pi / 0.8))  // conducting the subagents
            p.lArm.rot = CGFloat(10 * sin(t * 2 * .pi / 0.8 + .pi))
            p.eyeDX = 3
            blink(&p, t)
            finish(c, &p, sc, prop: drawBaton)
        case .tool:
            p = workingPose(t * 0.8)
            p.rArm.rot = CGFloat(-10 + 18 * sin(t * 2 * .pi / 0.9))
            finish(c, &p, sc, prop: drawWrench)
        }
    }

    private static func drawLaptop(_ c: CGContext) {
        c.setFillColor(C.steelDark)
        c.fill(CGRect(x: 30, y: 32, width: 48, height: 24))      // lid, seen from behind
        c.setFillColor(C.steel)
        c.fill(CGRect(x: 22, y: 56, width: 64, height: 5))       // keyboard deck
        c.setFillColor(C.paper)
        c.fill(CGRect(x: 51, y: 41, width: 6, height: 6))        // logo
    }

    private static func drawTerminal(_ c: CGContext, _ t: Double) {
        let r = CGRect(x: 124, y: 26, width: 56, height: 58)
        c.setFillColor(C.steelDark); c.fill(r.insetBy(dx: -2, dy: -2))
        c.setFillColor(X.screen); c.fill(r)
        let lines = Int(t / 0.35)
        var rng = LCG(lines / 6)
        c.setFillColor(X.term)
        for i in 0..<min(6, lines % 6 + 1) {
            let w = CGFloat(10 + 34 * rng.next())
            c.fill(CGRect(x: r.minX + 5, y: r.minY + 5 + CGFloat(i) * 8, width: w, height: 4))
        }
        if wrap(t, 0.8) < 0.4 {                                    // blinking cursor
            let row = CGFloat(min(6, lines % 6 + 1))
            c.fill(CGRect(x: r.minX + 5, y: r.minY + 5 + row * 8, width: 5, height: 5))
        }
    }

    private static func drawMagnifier(_ c: CGContext) {
        c.setFillColor(C.wood); c.fill(CGRect(x: 112, y: 26, width: 6, height: 14))
        c.setFillColor(C.steel); c.fill(CGRect(x: 102, y: 0, width: 26, height: 26))
        c.setFillColor(X.lens); c.fill(CGRect(x: 106, y: 4, width: 18, height: 18))
        c.setFillColor(C.paper); c.fill(CGRect(x: 109, y: 7, width: 4, height: 4))   // glint
        c.setFillColor(C.clay); c.fill(G.rArm)
    }

    private static func drawBaton(_ c: CGContext) {
        c.setFillColor(C.paper); c.fill(CGRect(x: 104, y: 6, width: 4, height: 24))
        c.setFillColor(C.clay); c.fill(G.rArm)
    }

    private static func drawWrench(_ c: CGContext) {
        c.setFillColor(C.steel)
        c.fill(CGRect(x: 110, y: 2, width: 6, height: 30))
        c.fill(CGRect(x: 103, y: -10, width: 20, height: 12))
        c.setFillColor(rgb(0x000000)); c.fill(CGRect(x: 109, y: -10, width: 8, height: 6))  // open jaw
        c.setFillColor(C.clay); c.fill(CGRect(x: G.rArm.minX, y: G.rArm.minY, width: G.rArm.width + 11, height: G.rArm.height))
    }

    private static func drawGlobe(_ c: CGContext, _ t: Double, compact: Bool) {
        let cx: CGFloat = compact ? 128 : 146, cy: CGFloat = compact ? 30 : 40, r: CGFloat = compact ? 14 : 18, cell: CGFloat = 4
        let shift = t * 10
        var y = cy - r
        while y < cy + r {
            var x = cx - r
            while x < cx + r {
                let dx = x + cell / 2 - cx, dy = y + cell / 2 - cy
                if dx * dx + dy * dy <= r * r {
                    let u = Double(x) + shift
                    let isLand = sin(u / 7) + cos(Double(y) / 5 + u / 11) > 0.55
                    c.setFillColor(isLand ? X.land : X.ocean)
                    c.fill(CGRect(x: x, y: y, width: cell, height: cell))
                }
                x += cell
            }
            y += cell
        }
    }

    // MARK: Sleeping, compacting, flinching

    private static func drawSleeping(_ c: CGContext, _ t: Double, _ sc: Scene) {
        var p = Pose()
        let b = sin(t * 2 * .pi / 4.5)
        p.bodySY = 0.94 + 0.03 * CGFloat(b)
        p.bodyDY = 5
        p.blink = 0.15
        p.eyeDY = 3
        p.lArm.dy = 8; p.rArm.dy = 8
        drawMascot(c, p)
        for i in 0..<3 {
            let u = wrap(t + Double(i) * 1.2, 3.6) / 3.6
            let px = CGFloat(2 + u * 2)
            let alpha = CGFloat(u < 0.15 ? u / 0.15 : 1 - (u - 0.15) / 0.85)
            glyph(c, ["####", "..#.", ".#..", "####"], at: CGPoint(x: 96 + CGFloat(u) * 26, y: 4 - CGFloat(u) * 24),
                  px: px, color: C.paper.copy(alpha: alpha)!)
        }
    }

    private static func drawCompacting(_ c: CGContext, _ t: Double, _ sc: Scene) {
        var p = Pose()
        let u = wrap(t, 1.1) / 1.1
        let squeeze = u < 0.5 ? power2InOut(u / 0.5) : 1 - power2InOut((u - 0.5) / 0.5)
        p.bodySY = CGFloat(1 - 0.28 * squeeze)
        p.eyes = squeeze > 0.4 ? .focused : .normal
        p.lArm.dy = CGFloat(10 * squeeze); p.rArm.dy = p.lArm.dy
        p.lArm.dx = CGFloat(-6 * squeeze); p.rArm.dx = CGFloat(6 * squeeze)
        drawMascot(c, p)
        let top = G.hip - G.body.height * p.bodySY            // the press rides on the body's top
        c.setFillColor(C.steelDark); c.fill(CGRect(x: 2, y: top - 7, width: 103, height: 7))
        c.setFillColor(C.steel); c.fill(CGRect(x: 48, y: -30, width: 11, height: top - 7 + 30))
    }

    private static func drawFlinch(_ c: CGContext, _ a: Double, _ sc: Scene) {
        var p = Pose()
        let k = CGFloat(1 - a / 2)
        p.eyes = .focused
        p.bodyDX = CGFloat(3 * sin(a * 55)) * k
        p.lArm.rot = 45 * k; p.rArm.rot = -45 * k
        p.bodyDY = 3 * k
        drawMascot(c, p)
        glyph(c, ["#", "#", "#", ".", "#"], at: CGPoint(x: 112, y: -2 - 4 * k), px: 5, color: X.alert)
    }

    // MARK: Subagent buddies: mini mascots hammering away next to the big one

    private static func drawBuddies(_ c: CGContext, _ t: Double, _ n: Int) {
        let k: CGFloat = 0.34
        for i in 0..<min(n, maxBuddies) {
            c.saveGState()
            let hop = CGFloat(abs(sin((t + Double(i) * 0.37) * .pi / 0.9))) * -8
            c.translateBy(x: buddyX + CGFloat(i) * buddyStep, y: G.ground * (1 - k) + hop)
            c.scaleBy(x: k, y: k)
            drawMascot(c, workingPose(t + Double(i) * 0.23), prop: drawHammer)
            c.restoreGState()
        }
    }

    // MARK: Finishing

    private static func drawCelebration(_ c: CGContext, _ sc: Scene) {
        let t = sc.t
        switch sc.celebration {
        case .classic:
            drawClassicDone(c, t)
        case .big:
            drawClassicDone(c, t)
            if t < celebrateDuration + 1 { drawFireworks(c, t) }
        case .fireworks, .dance:
            guard t < celebrateDuration else { drawFlagWave(c, t - celebrateDuration); return }
            if sc.celebration == .fireworks {
                drawFireworks(c, t)
                drawMascot(c, jumpPose(t))
            } else {
                drawNotes(c, t)
                drawMascot(c, dancePose(t))
            }
        }
    }

    private static func jumpPose(_ t: Double) -> Pose {
        var p = Pose()
        p.eyes = .happy
        let h = sin(wrap(t, 0.6) / 0.6 * .pi)
        p.gy = CGFloat(-12 * h)
        p.lArm.rot = CGFloat(20 + 55 * h); p.rArm.rot = -p.lArm.rot
        if h < 0.15 { p.bodySY = 0.94 }
        return p
    }

    private static func dancePose(_ t: Double) -> Pose {
        var p = Pose()
        p.eyes = .happy
        let beat = 0.4
        let ph = sin(t * .pi / beat)
        let left = Int(t / beat) % 2 == 0
        p.gx = CGFloat(8 * ph)
        p.bodyRot = CGFloat(5 * ph)
        p.gy = CGFloat(-3 * abs(ph))
        p.lArm.rot = left ? 75 : 10
        p.rArm.rot = left ? -10 : -75
        p.legLift = left ? [5, 5, 0, 0] : [0, 0, 5, 5]
        return p
    }

    private static func drawFireworks(_ c: CGContext, _ t: Double) {
        let launches: [(Double, CGFloat, CGFloat)] = [(0.0, 150, -58), (0.7, -8, -66), (1.4, 120, -72), (2.1, 30, -52)]
        for (i, (t0, x, peak)) in launches.enumerated() {
            let u = t - t0
            guard u >= 0, u < 1.4 else { continue }
            if u < 0.45 {                                          // rocket climbing with a trail
                let y = CGFloat(lerp(84, Double(peak), power2Out(u / 0.45)))
                c.setFillColor(C.gold); c.fill(CGRect(x: x, y: y, width: 4, height: 6))
                c.setFillColor(C.paper.copy(alpha: 0.45)!); c.fill(CGRect(x: x + 1, y: y + 8, width: 2, height: 10))
            } else {                                               // burst: a ring that spreads and falls
                let v = (u - 0.45) / 0.95
                let r = 6 + 30 * power2Out(v)
                let col = C.confetti[i % C.confetti.count].copy(alpha: CGFloat(1 - v * v))!
                c.setFillColor(col)
                for j in 0..<12 {
                    let a = Double(j) / 12 * 2 * .pi
                    let px = Double(x) + 2 + cos(a) * r, py = Double(peak) + sin(a) * r + 18 * v * v
                    c.fill(CGRect(x: (px / 2).rounded() * 2, y: (py / 2).rounded() * 2, width: 4, height: 4))
                }
            }
        }
    }

    private static func drawNotes(_ c: CGContext, _ t: Double) {
        for i in 0..<3 {
            let u = wrap(t + Double(i) * 0.6, 1.8) / 1.8
            let x = CGFloat(110 + Double(i % 2) * 18 + 6 * sin(u * 6))
            let col = C.confetti[(i + Int(t / 1.8)) % C.confetti.count].copy(alpha: CGFloat(1 - u))!
            glyph(c, ["..###", "..#.#", "..#..", "###..", "###.."], at: CGPoint(x: x, y: 30 - CGFloat(u) * 50), px: 3, color: col)
        }
    }

    // MARK: Helpers

    static func glyph(_ c: CGContext, _ rows: [String], at o: CGPoint, px: CGFloat, color: CGColor) {
        var rects: [CGRect] = []
        for (r, row) in rows.enumerated() {
            for (col, ch) in row.enumerated() where ch == "#" {
                rects.append(CGRect(x: o.x + CGFloat(col) * px, y: o.y + CGFloat(r) * px, width: px, height: px))
            }
        }
        c.setFillColor(color)
        c.beginPath(); c.addRects(rects); c.fillPath()
    }

    static func shouldSleep(idleFor: Double) -> Bool { idleFor >= sleepAfter }
}
