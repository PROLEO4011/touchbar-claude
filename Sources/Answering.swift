import Cocoa

/// Answering from the bar: the open prompt's keys in the info strip, and Hold to stop. Touchbar
/// Claude Assist presses the matching buttons in the Claude app (kept apart from MascotView.swift
/// to keep that file short).
extension MascotView {
    /// One of the open prompt's keys in the info strip: Touchbar Claude Assist presses the same
    /// button in the Claude app. A PC session's next-step answer goes straight to the PC instead
    /// when its box isn't on screen in the app. Failing both, the Claude app comes forward on that
    /// session so you can press it there.
    func pressPromptKey(_ i: Int) {
        guard !isSending, let (s, p, key) = currentPrompt(), p.options.indices.contains(i) else { return }
        model.attention.markSeen(s.id)
        // In the app a pick-any option is a checkbox named with its description too ("Red First
        // option"); other answers go by their label alone. Try the likelier first.
        let name = p.options[i], detail = p.details.indices.contains(i) ? p.details[i] : ""
        let full = detail.isEmpty ? name : "\(name) \(detail)"
        let labels = p.multi ? [full, name] : [name, full]
        let byHand = { [weak self] in                          // nothing could answer it: over to you
            guard let self else { return }
            self.sending = nil
            self.model.activateFocusApp(sid: s.id)
            self.flash = ("Answer in the app", true, self.now)
        }
        sending = (i, now)
        guard p.kind == .nextStep, model.fleet.remote.contains(s.id) else {
            return Assist.ready ? pressLocal(s, p, key, i, labels) : byHand()
        }
        // A PC session's next-step box. Its button in the Claude app sends the answer, as a click
        // does. When the box isn't on screen there (or Assist is off), the answer goes straight to
        // the PC, where its Stop hook waits for one.
        let toPC = { [weak self] in
            RemoteServer.shared.answerPC(sid: s.id, text: name) { ok in
                guard let self else { return }
                Self.trace("handed \"\(name)\" to the PC's hook: \(ok ? "taken" : "no hook waiting")")
                guard ok else { return byHand() }
                self.sending = nil
                self.advance(s, p, key)
                self.dismissBox(s, p)
            }
        }
        Self.trace("answering \"\(model.fleet.label(s.id))\" with \(name)", fresh: true)
        guard Assist.ready, model.fleet.visible?.contains(s.id) ?? true else { return toPC() }
        answerInApp(s, p, key, labels, otherwise: toPC)
    }

    /// After an answer went straight to the PC, the box stays up in the Claude app until Claude's
    /// reply starts, where clicking it would send the answer again. Its Dismiss is pressed (the app
    /// stays where it is), but only when that session's pane shows this very box, so another
    /// pane's box is never touched.
    private func dismissBox(_ s: StatusModel.Session, _ p: PendingPrompt) {
        guard Assist.ready else { return }
        let title = model.fleet.label(s.id), head = "AXStaticText " + String(p.question.prefix(40))
        readPane(title) { lines in
            guard let lines, lines.contains("AXButton Dismiss"), lines.contains(where: { $0.hasPrefix(head) }) else {
                return Self.trace("box not on screen in the app: left as it is")
            }
            Assist.send(["op": "press", "label": "Dismiss", "context": [p.question], "roles": ["AXButton"], "levels": 6]) { ok, why in
                Self.trace("dismissed the box in the app: \(ok ? "ok" : why)")
            }
        }
    }

    /// A session on this Mac: presses the answer in the Claude app.
    private func pressLocal(_ s: StatusModel.Session, _ p: PendingPrompt, _ key: String, _ i: Int, _ labels: [String]) {
        pressAny(labels, near: p.question) { [weak self] ok, _ in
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

    /// A PC session's next-step answer, pressed in the Claude app: a Remote Control box's buttons
    /// now send the answer when clicked (they used to only put it in the message box). A Claude
    /// window that isn't in front can't be read and doesn't update, so the app comes forward for
    /// the moment this takes, then you're put back. `otherwise` runs when the button isn't there.
    private func answerInApp(_ s: StatusModel.Session, _ p: PendingPrompt, _ key: String, _ labels: [String],
                             otherwise: @escaping () -> Void) {
        let wasInFront = NSWorkspace.shared.frontmostApplication
        let moved = wasInFront?.bundleIdentifier != "com.anthropic.claudefordesktop"
        if moved {
            model.activateFocusApp(sid: s.id)
            Self.trace("brought the Claude app forward")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (moved ? 0.4 : 0)) { [weak self] in
            self?.pressWhenShown(labels, near: p.question) { ok, why in
                guard let self else { return }
                Self.trace("pressed the answer: \(ok ? "ok" : why)")
                if moved, let app = wasInFront {                  // back to what you were doing
                    app.activate(options: [.activateIgnoringOtherApps])   // a plain activate() from the bar is refused
                }
                // The box is replaced as it's pressed, which macOS reports as a press that didn't take.
                guard ok || why.contains("didn't take the press") else { return otherwise() }
                self.sending = nil
                self.advance(s, p, key)
            }
        }
    }

    /// Presses the answer once it's on screen: a Claude window that has just come forward redraws
    /// its panes, and for a moment the box's buttons aren't there yet. Looks again a few times.
    private func pressWhenShown(_ labels: [String], near context: String, tries: Int = 8, done: @escaping (Bool, String) -> Void) {
        pressAny(labels, near: context) { [weak self] ok, why in
            guard !ok, why.contains("on screen"), tries > 1, let self else { return done(ok, why) }
            Self.trace("not on screen yet, looking again")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.pressWhenShown(labels, near: context, tries: tries - 1, done: done)
            }
        }
    }

    /// Each step of the last Remote Control answer (assist/trace.txt), for diagnosis.
    static func trace(_ line: String, fresh: Bool = false) {
        let url = Assist.dir.appendingPathComponent("trace.txt")
        let old = fresh ? "" : ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
        try? (old + "\(Date()) \(line)\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// What one session's pane shows (its roles and short labels), from Assist's list of the app's
    /// elements, which is deleted straight after: it holds snippets of your conversations. nil when
    /// the pane couldn't be found.
    private func readPane(_ title: String, done: @escaping ([String]?) -> Void) {
        Assist.send(["op": "dump"]) { ok, _ in
            let url = Assist.dir.appendingPathComponent("dump.txt")
            let text = ok ? (try? String(contentsOf: url, encoding: .utf8)) : nil
            try? FileManager.default.removeItem(at: url)
            guard let text else { return done(nil) }
            var lines: [String]?
            for raw in text.split(separator: "\n") {
                let l = raw.trimmingCharacters(in: .whitespaces)
                if l.hasSuffix(", rename session") {                   // each pane starts with its title
                    if lines != nil { break }
                    if l == "AXButton \(title), rename session" { lines = [] }
                } else {
                    lines?.append(l)
                }
            }
            done(lines)
        }
    }

    /// A pick-any question's Submit.
    func submitPrompt() {
        guard !isSending, let (s, p, key) = currentPrompt(), Assist.ready else { return }
        sending = (InfoChip.submitKey, now)
        pressAny(["Submit"], near: p.question) { [weak self] ok, _ in
            guard let self else { return }
            self.sending = nil
            ok ? self.advance(s, p, key) : self.failed(s)
        }
    }

    /// One part answered: on to the next part, or done.
    func advance(_ s: StatusModel.Session, _ p: PendingPrompt, _ key: String) {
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

    func failed(_ s: StatusModel.Session) {
        flash = ("Do it in the app", false, now)
        model.activateFocusApp(sid: s.id)
    }

    /// Asks Assist to press the first of `labels` it finds next to the question. The question alone
    /// tells the right button apart (it sits right by its answers), so Assist only looks a few
    /// levels up: much quicker than searching for the pane too.
    func pressAny(_ labels: [String], near context: String, levels: Int = 6, done: @escaping (Bool, String) -> Void) {
        var rest = labels.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        guard !rest.isEmpty else { return done(false, "nothing to press") }
        let label = rest.removeFirst()
        Assist.send(["op": "press", "label": label, "context": [context], "levels": levels]) { [weak self] ok, why in
            if ok || rest.isEmpty { done(ok, why) } else { self?.pressAny(rest, near: context, levels: levels, done: done) }
        }
    }
}
