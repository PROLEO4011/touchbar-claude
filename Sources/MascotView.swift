import Cocoa

/// The Touch Bar view. The tray icon (compact) always shows the mascot; the full bar switches
/// between one session, a lane per session, a permission prompt, and the info strip.
///
/// Interaction follows Apple's Touch Bar guidance: plain taps on key-like buttons (the ⓘ key at
/// the right end, next to the Control Strip, opens the info strip; ✕ closes it), a swipe to
/// scroll the strip, and press-and-hold only where it protects an important action (Allow).
final class MascotView: NSView {
    enum Mode { case single, lanes, ask }
    enum Target: Equatable { case allow, deny, option(Int), done, info, laneInfo(Int), lane(Int), main, scroll, key(Int), tray }
    private struct Press {
        var target: Target; var start: Double; var point: CGPoint; var consumed = false
        /// The info strip scrolls under this finger (it can land on one of the prompt's keys and still drag).
        var scrolls: Bool { if case .key = target { return true }; return target == .scroll }
    }

    let model: StatusModel
    let compact: Bool
    var onTap: ((CGPoint) -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    var onDoubleTap: ((CGPoint) -> Void)?
    var onTouchDown: (() -> Void)?      // a finger landed: time to redraw faster

    static let holdTime = 0.45          // tray icon: hold for info
    static let allowHoldTime = 1.2      // hold to approve a permission prompt
    static let stopHoldTime = 1.0       // hold to stop a working session
    static let infoIdleClose = 20.0     // the info strip closes itself after this long untouched
    /// One width for every mode, reaching the Control Strip so the ⓘ key sits with the system keys.
    static let fullWidth: CGFloat = 624

    private var press: Press?
    private var drain: (target: Target, from: Double, at: Double)?   // a released hold emptying out
    private var pendingTap: DispatchWorkItem?
    private var lastTap: (target: Target, at: Double)?
    private var allowHintUntil = 0.0
    private var flash: (text: String, ok: Bool, at: Double)?
    private var laneSeen: [String: Double] = [:]
    private var lastLook = "", lookChangedAt = 0.0
    private var scroller = Scroller()
    private var lastTick = 0.0
    private var touchedSinceOpen = false
    /// An answer or Stop on its way to the Claude app (pressing takes Assist a moment): which key,
    /// and since when. Further taps wait until it's done, so one tap is one press.
    private var sending: (key: Int, at: Double)?
    /// Answering a question from the bar: which of its parts you're on, and what you've ticked.
    private var promptStep: [String: Int] = [:]
    private var ticked: [String: Set<Int>] = [:]
    private var isSending: Bool { sending.map { now - $0.at < 6 } ?? false }
    // A question being answered on the bar: which one, answers so far, current multiple-choice picks.
    private var quiz: (askID: String, index: Int, answers: [String: String], picked: Set<Int>)?

    var detailsUntil = 0.0
    private var infoOpenedAt = 0.0
    var showingDetails: Bool { !compact && now < detailsUntil }
    /// Something is following a finger or still moving from one (a press, a drag, a glide, the
    /// strip sliding in): the bar redraws at 60 fps then, and at 30 the rest of the time.
    var wantsFastFrames: Bool {
        press != nil || !scroller.isSettled || (showingDetails && now - infoOpenedAt < 0.4)
    }
    private var now: Double { CACurrentMediaTime() }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(model: StatusModel, compact: Bool) {
        self.model = model
        self.compact = compact
        super.init(frame: NSRect(x: 0, y: 0, width: compact ? 46 : MascotView.fullWidth, height: 30))
        wantsLayer = true
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: wantedWidth, height: 30) }

    var mode: Mode {
        if compact { return .single }
        if Fleet.approveEnabled && !model.fleet.asks.isEmpty { return .ask }
        return model.laneCount >= 2 && model.preview == nil ? .lanes : .single
    }
    var wantedWidth: CGFloat { compact ? 46 : Self.fullWidth }

    // MARK: Info strip

    /// The ⓘ / ✕ key: open the info strip, or close it.
    func cycleDetails() { showingDetails ? closeInfo() : showDetails() }

    func showDetails() {
        detailsUntil = now + Self.infoIdleClose
        infoOpenedAt = now
        scroller = Scroller()
        touchedSinceOpen = false
    }

    private func closeInfo() { detailsUntil = 0; model.focusOverride = nil }

    func infoChips() -> [InfoChip] {
        let (d, l, loading) = model.detailInfo()
        let focus = model.focusSession
        let cur = currentPrompt()
        let busy = focus.map { $0.state == "working" || $0.state == "compacting" } ?? false
        return InfoStrip.chips(d, l, DayStats.today(), loading: loading, prompt: cur?.p,
                               picked: cur.map { ticked[$0.key] ?? [] } ?? [], canStop: busy && Assist.ready)
    }

    /// The open prompt of the session the info is about, at the part you're answering.
    private func currentPrompt() -> (s: StatusModel.Session, p: PendingPrompt, key: String)? {
        guard let s = model.focusSession, let base = model.pending(for: s) else { return nil }
        let key = s.id + base.id
        return (s, base.step(promptStep[key] ?? 0), key)
    }

    // MARK: Layout & hit testing

    private var infoKey: CGRect { Feedback.keyRect(rightEdge: bounds.maxX - 1, in: bounds) }
    private var infoArea: CGRect { CGRect(x: 52, y: bounds.minY, width: infoKey.minX - 10 - 52, height: bounds.height) }

    private func laneRect(_ i: Int, of n: Int) -> CGRect {
        let w = bounds.width / CGFloat(max(1, n))
        return CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
    }

    private func laneIndex(at p: CGPoint) -> Int? {
        let n = model.lanes().count
        guard n > 0 else { return nil }
        return max(0, min(n - 1, Int(p.x / (bounds.width / CGFloat(n)))))
    }

    /// Which session a point on the bar belongs to, in lanes mode.
    func laneSession(at p: CGPoint) -> String? {
        guard mode == .lanes, !showingDetails, let i = laneIndex(at: p) else { return nil }
        return model.lanes()[i].sid
    }

    private func target(at p: CGPoint) -> Target {
        if compact { return .tray }
        let slop: CGFloat = 6                                   // keys are small; be generous
        if mode == .ask, let ask = model.fleet.asks.first, let q = currentQuestion(ask) {
            let l = QuestionPanel.layout(bounds, q)
            if let i = l.options.firstIndex(where: { $0.insetBy(dx: -3, dy: -4).contains(p) }) { return .option(i) }
            if let d = l.done, d.insetBy(dx: -3, dy: -4).contains(p) { return .done }
            return .main
        }
        if mode == .ask {
            let l = AskPanel.layout(bounds)
            if l.allow.insetBy(dx: -4, dy: -4).contains(p) { return .allow }
            if l.deny.insetBy(dx: -4, dy: -4).contains(p) { return .deny }
            return .main
        }
        if showingDetails {
            if infoKey.insetBy(dx: -slop, dy: -slop).contains(p) { return .info }
            if let k = InfoStrip.keyRects(infoChips(), area: infoArea, scrollX: scroller.x)
                .first(where: { $0.rect.insetBy(dx: -2, dy: -3).contains(p) }) { return .key(k.index) }
            return p.x < 48 ? .main : .scroll
        }
        if mode == .lanes {
            guard let i = laneIndex(at: p) else { return .main }
            let n = model.lanes().count
            if Feedback.keyRect(rightEdge: laneRect(i, of: n).maxX - 3, in: bounds, small: true)
                .insetBy(dx: -slop, dy: -slop).contains(p) { return .laneInfo(i) }
            return .lane(i)
        }
        return infoKey.insetBy(dx: -slop, dy: -slop).contains(p) ? .info : .main
    }

    // MARK: Touches

    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        let p = t.location(in: self)
        let tg = target(at: p)
        press = Press(target: tg, start: now, point: p)
        drain = nil
        onTouchDown?()
        if showingDetails { detailsUntil = now + Self.infoIdleClose; touchedSinceOpen = true }
        if press?.scrolls == true { scroller.begin(at: p.x, t: now) }
    }

    override func touchesMoved(with event: NSEvent) {
        guard var pr = press, let t = event.touches(matching: .moved, in: self).first else { return }
        pr.point = t.location(in: self)
        press = pr
        if pr.scrolls {
            scroller.move(to: pr.point.x, t: now)
            needsDisplay = true                  // follow the finger now, not at the next frame tick
        }
        // Sliding off the Allow key lets go of it.
        if pr.target == .allow, !AskPanel.layout(bounds).allow.insetBy(dx: -24, dy: -24).contains(pr.point) {
            release(cancelled: true)
        }
    }

    override func touchesEnded(with event: NSEvent) { release(cancelled: false) }
    override func touchesCancelled(with event: NSEvent) { release(cancelled: true) }

    /// Called every frame: scroll physics, and holds complete the moment they're full.
    func tick() {
        let t = now
        scroller.step(dt: lastTick == 0 ? 0 : min(0.1, t - lastTick))
        lastTick = t
        guard var pr = press, !pr.consumed else { return }
        let held = t - pr.start
        if pr.target == .key(InfoChip.stopKey), held >= Self.stopHoldTime, scroller.moved < 8 {
            press?.consumed = true
            stopFocusSession()
            return
        }
        if pr.target == .allow, held >= Self.allowHoldTime, let ask = model.fleet.asks.first {
            model.fleet.answer(ask, allow: true)
            flash = ("Allowed", true, t)
            pr.consumed = true
        } else if pr.target == .tray, held >= Self.holdTime {
            pr.consumed = true
            onLongPress?(pr.point)
        }
        press = pr
    }

    private func release(cancelled: Bool) {
        guard let pr = press else { return }
        press = nil
        if pr.scrolls { scroller.end(t: now) }
        guard !pr.consumed else { return }
        let held = now - pr.start
        if pr.target == .allow { drain = (.allow, min(1, max(held / Self.allowHoldTime, 0.18)), now) }
        guard !cancelled else { return }
        switch pr.target {
        case .deny:
            if let ask = model.fleet.asks.first {
                model.fleet.answer(ask, allow: false)
                flash = ("Denied", false, now)
            }
        case .allow:
            allowHintUntil = now + 1.8                 // a tap nudges the fill and says to hold
        case .option(let i):
            guard let ask = model.fleet.asks.first, let q = currentQuestion(ask), q.options.indices.contains(i) else { break }
            if q.multi {
                if quiz?.picked.contains(i) == true { quiz?.picked.remove(i) } else { quiz?.picked.insert(i) }
            } else {
                answerCurrent(ask, q, q.options[i])
            }
        case .done:
            guard let ask = model.fleet.asks.first, let q = currentQuestion(ask), let picked = quiz?.picked, !picked.isEmpty else { break }
            answerCurrent(ask, q, picked.sorted().map { q.options[$0] }.joined(separator: ", "))
        case .info:
            model.focusOverride = nil
            cycleDetails()
        case .laneInfo(let i):
            let lanes = model.lanes()
            if lanes.indices.contains(i) { model.focusOverride = lanes[i].sid; showDetails() }
        case .scroll:
            break
        case .key(let i) where i == InfoChip.stopKey:
            if scroller.moved < 8 { flash = ("Hold to stop", false, now) }   // a tap only says how
        case .key(let i) where i == InfoChip.submitKey:
            if scroller.moved < 8 { submitPrompt() }
        case .key(let i):
            if scroller.moved < 8 { pressPromptKey(i) }       // a tap, not the start of a swipe
        case .tray:
            onTap?(pr.point)
        case .lane(let i) where { if case .asks = model.lanes()[safe: i]?.look { return true }; return false }():
            // A session asking you something: open its info, where the question and its buttons are.
            model.focusOverride = model.lanes()[i].sid
            showDetails()
        case .main, .lane:
            // Wait a moment for a second tap: double-tap plays the mascot's next trick.
            if let last = lastTap, last.target == pr.target, now - last.at < 0.32 {
                pendingTap?.cancel(); pendingTap = nil; lastTap = nil
                onDoubleTap?(pr.point)
            } else {
                lastTap = (pr.target, now)
                let p = pr.point
                let item = DispatchWorkItem { [weak self] in self?.lastTap = nil; self?.onTap?(p) }
                pendingTap = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: item)
            }
        }
    }

    /// One of the open prompt's keys in the info strip: Touchbar Claude Assist presses the same
    /// button in the Claude app. Without it (or if it can't find the button), the Claude app comes
    /// forward on that session so you can press it there.
    private func pressPromptKey(_ i: Int) {
        guard !isSending, let (s, p, key) = currentPrompt(), p.options.indices.contains(i) else { return }
        model.attention.markSeen(s.id)
        guard Assist.ready else {
            model.activateFocusApp(sid: s.id)
            flash = ("Answer in the app", true, now)
            return
        }
        sending = (i, now)
        // In the app a pick-any option is a checkbox named with its description too ("Red First
        // option"); other answers go by their label alone. Try the likelier first.
        let name = p.options[i], detail = p.details.indices.contains(i) ? p.details[i] : ""
        let full = detail.isEmpty ? name : "\(name) \(detail)"
        pressAny(p.multi ? [full, name] : [name, full], near: p.question) { [weak self] ok in
            guard let self else { return }
            self.sending = nil
            guard ok else { return self.failed(s) }
            if p.kind == .question && p.multi {                // ticked (or unticked): more can follow
                self.ticked[key, default: []].formSymmetricDifference([i])
            } else {
                self.advance(s, p, key)
            }
        }
    }

    /// A pick-any question's Submit.
    private func submitPrompt() {
        guard !isSending, let (s, p, key) = currentPrompt(), Assist.ready else { return }
        sending = (InfoChip.submitKey, now)
        pressAny(["Submit"], near: p.question) { [weak self] ok in
            guard let self else { return }
            self.sending = nil
            ok ? self.advance(s, p, key) : self.failed(s)
        }
    }

    /// One part answered: on to the next part, or done.
    private func advance(_ s: StatusModel.Session, _ p: PendingPrompt, _ key: String) {
        ticked[key] = nil
        if p.kind == .question && p.index + 1 < p.count {
            promptStep[key] = p.index + 1
            flash = ("Next question", true, now)
        } else {
            model.attention.answered.insert(key)
            flash = ("Sent", true, now)
            closeInfo()
        }
    }

    private func failed(_ s: StatusModel.Session) {
        flash = ("Do it in the app", false, now)
        model.activateFocusApp(sid: s.id)
    }

    /// Asks Assist to press the first of `labels` it finds next to the question. The question alone
    /// tells the right button apart (it sits right by its answers), so Assist only looks a few
    /// levels up: much quicker than searching for the pane too.
    private func pressAny(_ labels: [String], near question: String, done: @escaping (Bool) -> Void) {
        var rest = labels.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard !rest.isEmpty else { return done(false) }
        let label = rest.removeFirst()
        Assist.send(["op": "press", "label": label, "context": [question], "levels": 6]) { [weak self] ok, _ in
            if ok || rest.isEmpty { done(ok) } else { self?.pressAny(rest, near: question, done: done) }
        }
    }

    /// "Hold to stop" held down long enough: Assist presses the session's Stop button.
    private func stopFocusSession() {
        guard !isSending, let s = model.focusSession else { return }
        sending = (InfoChip.stopKey, now)
        Assist.send(["op": "stop", "context": [model.fleet.label(s.id)]]) { [weak self] ok, _ in
            guard let self else { return }
            self.sending = nil
            self.flash = ok ? ("Stopped", true, self.now) : ("Couldn't stop it", false, self.now)
            if !ok { self.model.activateFocusApp(sid: s.id) }
        }
    }

    private var stopHoldProgress: Double {
        guard let pr = press, !pr.consumed, pr.target == .key(InfoChip.stopKey), scroller.moved < 8 else { return 0 }
        return min(1, (now - pr.start) / Self.stopHoldTime)
    }

    /// The question currently on the bar for `ask` (nil if it isn't a question).
    private func currentQuestion(_ ask: PermissionAsk) -> QuestionPanel.Question? {
        let qs = ask.questions
        guard !qs.isEmpty else { return nil }
        if quiz?.askID != ask.id { quiz = (ask.id, 0, [:], []) }
        return qs.indices.contains(quiz!.index) ? qs[quiz!.index] : nil
    }

    private func answerCurrent(_ ask: PermissionAsk, _ q: QuestionPanel.Question, _ answer: String) {
        guard var z = quiz else { return }
        z.answers[q.question] = answer
        z.index += 1
        z.picked = []
        quiz = z
        if z.index >= ask.questions.count {                 // all answered: send them
            model.fleet.answer(ask, answers: z.answers)
            flash = ("Answered", true, now)
            quiz = nil
        }
    }

    /// How full the Allow key is (0...1), including the short drain after letting go.
    private func allowProgress() -> Double {
        if let pr = press, pr.target == .allow, !pr.consumed { return min(1, (now - pr.start) / Self.allowHoldTime) }
        if let d = drain, d.target == .allow {
            let k = 1 - (now - d.at) / 0.35
            return k > 0 ? d.from * power2Out(k) : 0
        }
        return 0
    }

    private func isPressed(_ target: Target) -> Bool { press.map { $0.target == target && !$0.consumed } ?? false }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        if compact {
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: true)
            if model.wantsALook {                                 // something finished or asks you: a dot
                c.setFillColor(CGColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1))
                c.fillEllipse(in: CGRect(x: bounds.maxX - 9, y: bounds.minY + 2, width: 7, height: 7))
            }
            if isPressed(.tray) { Feedback.highlight(c, bounds.insetBy(dx: 1, dy: 1)) }
            return
        }
        if !showingDetails && model.focusOverride != nil && press == nil { model.focusOverride = nil }
        let m = mode
        let look = showingDetails && m != .ask ? "info" : "\(m)"
        if look != lastLook { lastLook = look; lookChangedAt = now }
        let fade = reduceMotion ? 1 : power2Out(min(1, (now - lookChangedAt) / 0.25))   // crossfade between views
        c.saveGState()
        c.setAlpha(CGFloat(fade))
        drawContent(c, mode: m)
        c.restoreGState()
        if let f = flash {
            if now - f.at < Feedback.flashTime { Feedback.flash(c, bounds, text: f.text, ok: f.ok, age: reduceMotion ? 0.5 : now - f.at) }
            else { flash = nil }
        }
    }

    private func drawContent(_ c: CGContext, mode m: Mode) {
        if m == .ask, let ask = model.fleet.asks.first, let q = currentQuestion(ask) {
            QuestionPanel.draw(c, bounds: bounds, q: q, index: quiz?.index ?? 0, count: ask.questions.count,
                               selected: quiz?.picked ?? [], pressed: { [weak self] i in self?.isPressed(.option(i)) ?? false },
                               donePressed: isPressed(.done), label: model.fleet.label(ask.sid), t: now)
            return
        }
        if m == .ask, let ask = model.fleet.asks.first {
            AskPanel.draw(c, bounds: bounds, ask: ask, count: model.fleet.asks.count, label: model.fleet.label(ask.sid),
                          hint: now < allowHintUntil, allowProgress: allowProgress(), denyPressed: isPressed(.deny), t: now)
            return
        }
        if showingDetails {
            drawInfo(c)
            return
        }
        if m == .lanes {
            let lanes = model.lanes()
            for l in lanes where laneSeen[l.sid] == nil { laneSeen[l.sid] = now }
            laneSeen = laneSeen.filter { id, _ in lanes.contains { $0.sid == id } }
            let instant = reduceMotion
            LaneRenderer.draw(c, bounds: bounds, lanes: lanes, hidden: model.hiddenLaneCount, t: now,
                              appear: { [now, laneSeen] sid in instant ? 1 : min(1, (now - (laneSeen[sid] ?? 0)) / 0.35) },
                              pressed: { [weak self] i in self?.isPressed(.lane(i)) ?? false },
                              infoPressed: { [weak self] i in self?.isPressed(.laneInfo(i)) ?? false })
        } else {
            let key = infoKey
            Renderer.draw(c, bounds: CGRect(x: 0, y: 0, width: key.minX - 4, height: bounds.height), scene: model.scene(), compact: false)
            if isPressed(.main) { Feedback.highlight(c, CGRect(x: 2, y: 1, width: 76, height: bounds.height - 2)) }
            Feedback.key(c, key, symbol: "info.circle", pressed: isPressed(.info))
        }
    }

    private func drawInfo(_ c: CGContext) {
        let mini = NSRect(x: 0, y: 0, width: 46, height: bounds.height)
        Renderer.draw(c, bounds: mini, scene: model.infoScene(), compact: true)
        if isPressed(.main) { Feedback.highlight(c, mini.insetBy(dx: 1, dy: 1)) }
        let area = infoArea
        let chips = infoChips()
        scroller.maxX = max(0, InfoStrip.contentWidth(chips) - area.width)
        let age = now - infoOpenedAt
        // Opening: the strip slides in (the faded right edge and the indicator show it scrolls).
        let slide = reduceMotion ? 1 : power2Out(min(1, age / 0.28))
        let busy = scroller.dragging || !scroller.isSettled
        let sinceActivity = busy ? 0 : now - max(scroller.lastActivity, infoOpenedAt + 1.0)
        let indicator = max(0, min(1, 1 - (sinceActivity - 1.2) / 0.3))
        c.saveGState()
        c.translateBy(x: CGFloat(1 - slide) * 28, y: 0)
        c.setAlpha(CGFloat(slide))
        var down: Int?
        if let pr = press, !pr.consumed, case .key(let k) = pr.target, scroller.moved < 8 { down = k }
        InfoStrip.draw(c, area: area, chips: chips, scrollX: scroller.x, indicator: indicator, pressedKey: down,
                       stopHold: stopHoldProgress, sendingKey: isSending ? sending?.key : nil, t: now)
        c.restoreGState()
        Feedback.key(c, infoKey, symbol: "xmark", pressed: isPressed(.info))
    }
}
