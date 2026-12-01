import Cocoa

/// The info page: one horizontal strip of facts about the session and today, which you swipe
/// to scroll (with momentum and a rubber-band at the ends, like iOS).
struct InfoChip {
    let label: String
    let value: String
    var gauge: Double? = nil      // 0...1, drawn before the value
    var section = false           // a section heading ("TODAY") rather than a fact
    var wide = false              // long text (a question, a summary): not capped, you scroll to read it
    var key: Int? = nil           // a button: which of the open prompt's options it is
    var primary = false           // the button Claude recommends (a next-step box's first)

    var picked = false            // a pick-any option you've ticked
    var check = false             // a pick-any option (shows a tick, empty until ticked)
    static let stopKey = -1       // the "Hold to stop" key of a working session
    static let submitKey = -2     // a pick-any question's Submit
}

enum InfoStrip {
    private static let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private static let keyFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let gaugeW: CGFloat = 30
    private static let pad: CGFloat = 18           // space between chips (a divider sits in it)
    private static let clay = CGColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    static func chips(_ d: SessionDetails?, _ l: Limits?, _ s: DayStats, loading: Bool = false,
                      prompt: PendingPrompt? = nil, picked: Set<Int> = [], canStop: Bool = false) -> [InfoChip] {
        var out: [InfoChip] = []
        if canStop { out.append(InfoChip(label: "", value: "Hold to stop", key: InfoChip.stopKey)) }
        // Working through a task list: the step it's on (with how much is done), then the next.
        if let p = d?.plan.progress {
            out.append(InfoChip(label: "STEP \(p.number) OF \(p.total)", value: p.step, gauge: p.fraction, wide: true))
            if let n = p.next { out.append(InfoChip(label: "NEXT", value: n, wide: true)) }
        }
        // An open question or next-step box comes first: its question, a key per option, then
        // Claude's summary to scroll through.
        if let p = prompt {
            var tag = "CLAUDE ASKS"
            if p.kind == .question {
                tag = (p.header.isEmpty ? "QUESTION" : p.header.uppercased()) + (p.multi ? " · PICK ANY" : " · PICK ONE")
                if p.multi && !picked.isEmpty { tag += " · \(picked.count) TICKED" }
                if p.count > 1 { tag += " · \(p.index + 1)/\(p.count)" }
            }
            out.append(InfoChip(label: tag, value: p.question, wide: true))
            for (i, o) in p.options.enumerated() {
                out.append(InfoChip(label: "", value: o, key: i, primary: i == 0 && p.kind == .nextStep,
                                    picked: picked.contains(i), check: p.kind == .question && p.multi))
            }
            if p.kind == .question && p.multi {
                out.append(InfoChip(label: "", value: "Submit", key: InfoChip.submitKey, primary: !picked.isEmpty))
            }
            if !p.recap.isEmpty { out.append(InfoChip(label: "SUMMARY", value: p.recap, wide: true)) }
            out.append(InfoChip(label: "", value: "SESSION", section: true))
        }
        if let d {
            out.append(InfoChip(label: d.effort.isEmpty ? "MODEL" : "MODEL · \(d.effort.uppercased())", value: d.modelName))
            let ctx = Double(d.contextTokens) / Double(d.contextLimit)
            out.append(InfoChip(label: "CONTEXT", value: "\(Int((ctx * 100).rounded()))% · \(compactTokens(d.contextTokens))", gauge: ctx))
            if let l, let five = l.fiveHour {
                var v = "\(Int(five.rounded()))%"
                if let r = l.fiveReset { v += " · resets \(span(r - Date().timeIntervalSince1970))" }
                out.append(InfoChip(label: "5-HOUR LIMIT", value: v, gauge: five / 100))
                if let w = l.week { out.append(InfoChip(label: "WEEK LIMIT", value: "\(Int(w.rounded()))%", gauge: w / 100)) }
            }
            if let cost = l?.cost { out.append(InfoChip(label: "COST", value: String(format: "$%.2f", cost))) }
            if let w = d.outputTokens { out.append(InfoChip(label: "WRITTEN", value: "\(compactTokens(w)) tokens")) }
            if !d.project.isEmpty { out.append(InfoChip(label: "PROJECT", value: d.project)) }
            if !d.branch.isEmpty { out.append(InfoChip(label: "BRANCH", value: d.branch)) }
            if let st = d.startedAt { out.append(InfoChip(label: "SESSION", value: span(Date().timeIntervalSince(st)))) }
        } else {
            out.append(InfoChip(label: "SESSION", value: loading ? "Loading…" : "No Claude Code session yet"))
        }
        out.append(InfoChip(label: "", value: "TODAY", section: true))
        out.append(InfoChip(label: "PROMPTS", value: "\(s.prompts)"))
        out.append(InfoChip(label: "CLAUDE WORKED", value: span(s.worked)))
        out.append(InfoChip(label: "TASKS DONE", value: "\(s.tasks)"))
        if s.tasks > 0 { out.append(InfoChip(label: "LONGEST TASK", value: span(s.longest))) }
        out.append(InfoChip(label: "TOOL CALLS", value: "\(s.tools)"))
        if s.fails > 0 { out.append(InfoChip(label: "FAILED", value: "\(s.fails)")) }
        out.append(InfoChip(label: "SESSIONS", value: "\(s.sessions)"))
        return out
    }

    /// Minutes are enough here ("24m", "2h 13m").
    static func span(_ secs: Double) -> String {
        let m = Int(max(0, secs) / 60)
        return m < 1 ? "<1m" : (m < 60 ? "\(m)m" : "\(m / 60)h \(m % 60)m")
    }

    private static func width(_ s: String, _ f: NSFont) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: f]).size().width
    }

    /// Each chip sized to its content (capped, long branch names truncate).
    static func layout(_ chips: [InfoChip]) -> (frames: [(InfoChip, CGFloat, CGFloat)], total: CGFloat) {
        var x: CGFloat = 0
        var out: [(InfoChip, CGFloat, CGFloat)] = []
        for (i, ch) in chips.enumerated() {
            let w: CGFloat
            if ch.key != nil {
                w = min(200, max(ch.key == InfoChip.stopKey ? 112 : 84, width(ch.value, keyFont) + 24 + (ch.check ? Feedback.tickRoom : 0)))   // room for "Sending…"
            } else {
                let vw = width(ch.value, ch.section ? labelFont : valueFont) + (ch.gauge != nil ? gaugeW + 7 : 0)
                w = min(ch.wide ? 2400 : 170, max(width(ch.label, labelFont), vw)) + (ch.section ? 14 : 0)
            }
            out.append((ch, x, w))
            let nextIsKey = i + 1 < chips.count && chips[i + 1].key != nil
            x += w + (ch.key != nil && nextIsKey ? 6 : pad)          // keys sit together like a button row
        }
        return (out, max(0, x - pad))
    }

    /// The prompt's keys where they are on the bar right now (for taps).
    static func keyRects(_ chips: [InfoChip], area: CGRect, scrollX: CGFloat) -> [(index: Int, rect: CGRect)] {
        layout(chips).frames.compactMap { ch, cx, w in
            guard let k = ch.key else { return nil }
            let r = CGRect(x: area.minX + cx - scrollX, y: area.minY + 1, width: w, height: area.height - 2)
            return r.intersects(area) ? (k, r) : nil
        }
    }

    static func draw(_ c: CGContext, area: CGRect, chips: [InfoChip], scrollX: CGFloat, indicator: Double,
                     pressedKey: Int? = nil, stopHold: Double = 0, sendingKey: Int? = nil, t: Double = 0) {
        let (frames, total) = layout(chips)
        c.saveGState()
        c.clip(to: area)
        let todayLabel = NSColor(srgbRed: 1, green: 0.7, blue: 0.58, alpha: 0.7)   // the TODAY group keeps its tint off-screen
        var inToday = false
        for (i, (ch, cx, w)) in frames.enumerated() {
            if ch.section { inToday = ch.value == "TODAY" }
            let x = area.minX + cx - scrollX
            guard x + w > area.minX - 4, x < area.maxX + 4 else { continue }
            if let k = ch.key {
                let r = CGRect(x: x, y: area.minY + 1, width: w, height: area.height - 2)
                let down = pressedKey == k
                c.saveGState()
                if let sk = sendingKey, sk != k { c.setAlpha(0.4) }          // the other answers wait
                if down { c.translateBy(x: r.midX, y: r.midY); c.scaleBy(x: 0.94, y: 0.94); c.translateBy(x: -r.midX, y: -r.midY) }
                c.setFillColor(ch.primary || ch.picked ? clay.copy(alpha: down ? 0.75 : 0.55)! : CGColor(gray: 1, alpha: down ? 0.38 : 0.2))
                let shape = CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
                c.addPath(shape); c.fillPath()
                var label = ch.value
                if sendingKey == k {                                 // on its way to the Claude app
                    c.setFillColor(clay.copy(alpha: CGFloat(0.55 + 0.25 * sin(t * 2 * .pi / 0.9)))!)
                    c.addPath(shape); c.fillPath()
                    label = k == InfoChip.stopKey ? "Stopping…" : "Sending…"
                } else if k == InfoChip.stopKey, stopHold > 0 {    // fills while held, like Allow
                    c.saveGState(); c.addPath(shape); c.clip()
                    c.setFillColor(clay); c.fill(CGRect(x: r.minX, y: r.minY, width: r.width * CGFloat(stopHold), height: r.height))
                    c.restoreGState()
                    label = stopHold >= 0.98 ? "Stopping" : "Keep holding…"
                }
                let box: CGFloat = ch.check && sendingKey != k ? Feedback.tickRoom : 0
                let tw = min(width(label, keyFont), r.width - 12 - box)
                let x0 = r.midX - (tw + box) / 2, ty = r.midY - 8   // tick and label, centred together
                if box > 0 { Feedback.tick(c, at: CGPoint(x: x0 + 5.5, y: Feedback.capMiddle(ty, size: 12, weight: .semibold)), on: ch.picked) }
                text(label, keyFont, .white, at: NSPoint(x: x0 + box, y: ty), maxWidth: r.width - 12 - box)
                c.restoreGState()
                continue
            }
            if ch.section {
                let pill = CGRect(x: x, y: area.midY - 8, width: w, height: 16)
                c.setFillColor(clay.copy(alpha: 0.22)!)
                c.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil)); c.fillPath()
                text(ch.value, labelFont, NSColor(srgbRed: 1, green: 0.7, blue: 0.58, alpha: 1),
                     at: NSPoint(x: pill.minX + 7, y: pill.minY + 2.5), maxWidth: w)
            } else {
                text(ch.label, labelFont, inToday ? todayLabel : NSColor(white: 1, alpha: 0.45), at: NSPoint(x: x, y: area.minY + 1), maxWidth: w)
                var vx = x
                if let g = ch.gauge {
                    gauge(c, x: x, y: area.minY + 18, w: gaugeW, pct: g)
                    vx += gaugeW + 7
                }
                text(ch.value, valueFont, .white, at: NSPoint(x: vx, y: area.minY + 13), maxWidth: x + w - vx)
            }
            let next = i + 1 < frames.count ? frames[i + 1].0 : nil
            if next != nil && !ch.section && !(next?.section ?? false) && next?.key == nil {
                c.setFillColor(CGColor(gray: 1, alpha: 0.13))
                c.fill(CGRect(x: x + w + pad / 2, y: area.minY + 6, width: 1, height: area.height - 12))
            }
        }
        c.restoreGState()
        // Fade the edges where there's more to scroll to.
        let maxScroll = max(0, total - area.width)
        if scrollX > 1 { edgeFade(c, CGRect(x: area.minX, y: area.minY, width: 22, height: area.height), towardsRight: false) }
        if scrollX < maxScroll - 1 { edgeFade(c, CGRect(x: area.maxX - 22, y: area.minY, width: 22, height: area.height), towardsRight: true) }
        // Scroll indicator: where you are in the strip.
        if indicator > 0, maxScroll > 0 {
            let thumbW = max(24, area.width * area.width / total)
            let k = min(1, max(0, scrollX / maxScroll))
            c.setFillColor(CGColor(gray: 1, alpha: CGFloat(0.12 * indicator)))
            c.fill(CGRect(x: area.minX, y: area.maxY - 2, width: area.width, height: 1.5))
            c.setFillColor(CGColor(gray: 1, alpha: CGFloat(0.55 * indicator)))
            c.addPath(CGPath(roundedRect: CGRect(x: area.minX + (area.width - thumbW) * k, y: area.maxY - 2.25, width: thumbW, height: 2),
                             cornerWidth: 1, cornerHeight: 1, transform: nil))
            c.fillPath()
        }
    }

    static func contentWidth(_ chips: [InfoChip]) -> CGFloat { layout(chips).total }

    private static func edgeFade(_ c: CGContext, _ r: CGRect, towardsRight: Bool) {
        let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 1]) else { return }
        c.saveGState()
        c.clip(to: r)
        c.drawLinearGradient(g, start: CGPoint(x: towardsRight ? r.minX : r.maxX, y: 0),
                             end: CGPoint(x: towardsRight ? r.maxX : r.minX, y: 0), options: [])
        c.restoreGState()
    }

    private static func gauge(_ c: CGContext, x: CGFloat, y: CGFloat, w: CGFloat, pct: Double) {
        let h: CGFloat = 5
        c.setFillColor(CGColor(gray: 1, alpha: 0.18))
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: 2, cornerHeight: 2, transform: nil)); c.fillPath()
        let p = min(1, max(0, pct))
        let color: CGColor = p < 0.6 ? CGColor(srgbRed: 0.55, green: 0.82, blue: 0.49, alpha: 1)
            : p < 0.85 ? CGColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)
            : CGColor(srgbRed: 0.91, green: 0.40, blue: 0.36, alpha: 1)
        c.setFillColor(color)
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: max(2, w * CGFloat(p)), height: h), cornerWidth: 2, cornerHeight: 2, transform: nil)); c.fillPath()
    }

    private static func text(_ s: String, _ f: NSFont, _ col: NSColor, at p: NSPoint, maxWidth: CGFloat) {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: col, .paragraphStyle: para])
        a.draw(with: NSRect(x: p.x, y: p.y, width: max(0, maxWidth), height: f.pointSize + 5),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// Horizontal scrolling with iOS-like feel: drag 1:1, rubber-band past the ends, fling with
/// momentum that decays, and spring back into range.
struct Scroller {
    var x: CGFloat = 0
    var maxX: CGFloat = 0
    private var velocity: CGFloat = 0
    private(set) var dragging = false
    private var dragStartX: CGFloat = 0, startScroll: CGFloat = 0
    private var samples: [(t: Double, x: CGFloat)] = []
    private(set) var lastActivity = 0.0
    private var fingerX: CGFloat = 0          // where the strip sits under the finger, without the lead
    private var sinceMove = 0.0

    /// The Touch Bar shows each frame a beat late, so on a quick swipe the strip is drawn where
    /// the finger is heading: up to 25 ms ahead, from none below 150 pt/s to full at 600 pt/s.
    private static let lead = 0.025, leadFrom: CGFloat = 150, leadFull: CGFloat = 600, leadMax: CGFloat = 30

    mutating func begin(at px: CGFloat, t: Double) {
        dragging = true; velocity = 0; dragStartX = px; startScroll = x; fingerX = x
        samples = [(t, px)]; lastActivity = t; sinceMove = 0
    }

    mutating func move(to px: CGFloat, t: Double) {
        guard dragging else { return }
        samples.append((t, px)); samples = samples.filter { t - $0.t < 0.1 }
        var lead: CGFloat = 0
        let recent = samples.filter { t - $0.t < 0.05 }          // the finger's speed right now
        if let first = recent.first, t - first.t > 0.012 {
            let v = (px - first.x) / CGFloat(t - first.t)
            let k = min(1, max(0, (abs(v) - Self.leadFrom) / (Self.leadFull - Self.leadFrom)))
            lead = max(-Self.leadMax, min(Self.leadMax, v * CGFloat(Self.lead) * k))
        }
        fingerX = band(startScroll - (px - dragStartX))
        x = band(startScroll - (px + lead - dragStartX))
        sinceMove = 0
        lastActivity = t
    }

    private func band(_ raw: CGFloat) -> CGFloat {                // rubber band past either end
        raw < 0 ? raw * 0.35 : (raw > maxX ? maxX + (raw - maxX) * 0.35 : raw)
    }

    mutating func end(t: Double) {
        guard dragging else { return }
        dragging = false
        // Only the last 0.1 s counts: a finger that paused before lifting doesn't fling.
        let recent = samples.filter { t - $0.t < 0.1 }
        if let first = recent.first, let last = recent.last, last.t - first.t > 0.01 {
            velocity = -(last.x - first.x) / CGFloat(last.t - first.t)               // points per second
        }
        lastActivity = t
    }

    var moved: CGFloat { abs(x - startScroll) }

    mutating func step(dt: Double) {
        guard dt > 0 else { return }
        if dragging {                                                                 // finger paused: drop the lead
            sinceMove += dt
            if sinceMove > 0.05 { x += (fingerX - x) * CGFloat(1 - exp(-dt / 0.05)) }
            return
        }
        if x < 0 || x > maxX {                                                        // spring back
            let target: CGFloat = x < 0 ? 0 : maxX
            x += (target - x) * CGFloat(1 - exp(-dt / 0.07))
            velocity *= CGFloat(exp(-dt / 0.05))
            if abs(target - x) < 0.3 { x = target; velocity = 0 }
        } else if abs(velocity) > 5 {                                                 // momentum
            x += velocity * CGFloat(dt)
            velocity *= CGFloat(exp(-dt / 0.325))
        } else {
            velocity = 0
        }
    }

    var isSettled: Bool { !dragging && abs(velocity) <= 5 && x >= 0 && x <= maxX }
}
